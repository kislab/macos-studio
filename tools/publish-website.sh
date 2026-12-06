#!/bin/sh
# Publishes website/ to GitHub Pages at both addresses:
#   https://kislab.github.io/              (short link, repo kislab/kislab.github.io, branch main)
#   https://kislab.github.io/macos-studio/ (old link, this repo's gh-pages branch – keeps shared links working)
# "Was ist neu" needs no step: it reads native/Sources/MacOSStudio/Resources/CHANGELOG.md from main on every visit.
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
NAME=$(git log -1 --format=%an); MAIL=$(git log -1 --format=%ae)

publish() { # <repo url> <branch>
    TMP=$(mktemp -d)
    if git clone -q --depth 1 --branch "$2" "$1" "$TMP" 2>/dev/null; then :; else
        rm -rf "$TMP"; mkdir -p "$TMP"; git -C "$TMP" init -q -b "$2"; git -C "$TMP" remote add origin "$1"
    fi
    rsync -a --delete --exclude .git --exclude .nojekyll "$ROOT/website/" "$TMP"/
    touch "$TMP/.nojekyll"
    git -C "$TMP" add -A
    if git -C "$TMP" diff --cached --quiet 2>/dev/null && git -C "$TMP" rev-parse -q HEAD >/dev/null 2>&1; then
        echo "Unverändert: $1"
    else
        git -C "$TMP" -c user.name="$NAME" -c user.email="$MAIL" commit -q -m "Website $(date +%Y-%m-%d)"
        git -C "$TMP" push -q origin "$2"
        echo "Veröffentlicht: $1 ($2)"
    fi
    rm -rf "$TMP"
}

publish https://github.com/kislab/kislab.github.io.git main
publish "$(git remote get-url origin)" gh-pages
echo "Website: https://kislab.github.io/"
