#!/usr/bin/env python3
"""Packs the current rescue-stick program into one JSON update that rescue sticks download and install themselves.

It never touches the network: it only writes the payload. Upload the result to the server's `rescue_update` collection
the same way you push database updates (Server-Update), so every stick with internet gets the new version on its own.

Usage: python3 -I tools/stick-update.py [out.json] [--notes "Text"]
The version is read from Resources/Rescue/rettung_core.py (VERSION = "…").
"""
import base64, hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RESCUE = os.path.normpath(os.path.join(HERE, "..", "native", "Sources", "MacOSStudio", "Resources", "Rescue"))
# Only files inside the stick's osstudio/ folder; must match PROGRAM_FILES in rettung_core.py.
FILES = ("rettung.py", "rettung_core.py", "start.sh", "osstudio.yaml", "logo.png", "start.png", "autorun")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    notes = ""
    if "--notes" in sys.argv:
        i = sys.argv.index("--notes")
        notes = sys.argv[i + 1] if i + 1 < len(sys.argv) else ""
    out = args[0] if args else os.path.join(HERE, "..", "dist", "rescue_update.json")

    source = open(os.path.join(RESCUE, "rettung_core.py"), encoding="utf-8").read()
    m = re.search(r'^VERSION\s*=\s*"([^"]+)"', source, re.M)
    if not m:
        sys.exit("VERSION nicht in rettung_core.py gefunden.")
    version = m.group(1)

    files = {}
    for name in FILES:
        path = os.path.join(RESCUE, name)
        if not os.path.exists(path):
            print("übersprungen (fehlt):", name); continue
        files[name] = base64.b64encode(open(path, "rb").read()).decode()

    h = hashlib.sha256()
    for name in sorted(files):
        h.update(name.encode()); h.update(b"\0"); h.update(base64.b64decode(files[name]))
    payload = {"version": version, "notes": notes, "sha256": h.hexdigest(), "files": files}

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False)
    size = os.path.getsize(out)
    print(f"Update {version} geschrieben: {out} ({size // 1024} KB, {len(files)} Dateien)")
    print("Hochladen in die Collection „rescue_update“ (ein neuer Datensatz), dann holt sich jeder Stick mit Internet die Version von selbst.")


if __name__ == "__main__":
    main()
