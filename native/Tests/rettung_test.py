#!/usr/bin/env python3
"""Checks of the rescue stick's program logic (runs anywhere): python3 native/Tests/rettung_test.py"""
import json, os, sys, tempfile, threading, time, http.server
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../Sources/MacOSStudio/Resources/Rescue"))
import rettung_core as c

def disk(path, size, parts=(), **k): return dict(path=path, type="disk", size=size, model=k.get("model", "M"), vendor=k.get("vendor", "ATA "), serial=k.get("serial", "S"), tran=k.get("tran", "sata"), children=[dict(type="part", **p) for p in parts])
lsblk = json.dumps({"blockdevices": [
    dict(path="/dev/loop0", type="loop", size=9), dict(path="/dev/sr0", type="rom", size=9), dict(path="/dev/zram0", type="disk", size=9),
    disk("/dev/sda", 500e9, [dict(path="/dev/sda1", size=2e8, fstype="vfat", label="EFI"), dict(path="/dev/sda2", size=499e9, fstype="apfs")]),
    disk("/dev/sdb", 1e12, [dict(path="/dev/sdb2", size=99e10, fstype="exfat", label="Sicherung", mountpoints=[None])], tran="usb", vendor="WD", model="WD Elements"),
    disk("/dev/sdc", 3e9, [dict(path="/dev/sdc1", size=3e9, fstype="vfat", label="RESCUE1304", mountpoints=["/run/archiso/bootmnt"])]),
    disk("/dev/sdd", 8e9, [dict(path="/dev/sdd1", size=8e9, fstype="vfat", label="ALT")]), disk("/dev/sde", 0)]})
d = c.parse_disks(lsblk)
assert [x.path for x in d] == ["/dev/sda", "/dev/sdb", "/dev/sdd"], "rescue stick, empty and optical drives must be hidden"
assert d[1].name == "WD Elements" and d[0].kind == "Mac" and [p.fstype for p in d[0].readable_parts] == ["apfs"] and d[0].formats == "APFS" and d[1].formats == "exFAT"
usable, hints = c.targets(d, d[0])
assert [p.path for p in usable] == ["/dev/sdb2"] and len(hints) == 1 and "FAT32" in hints[0], "only exFAT is a target"
assert "APFS" in c.targets(d, d[1])[1][0]
assert not [p for p in c.targets(d, d[1])[0] if p.disk is d[1]], "the source is never a target"

def smart(**k): return c.parse_health(json.dumps(k))
attr = lambda i, v: {"id": i, "raw": {"value": v}}
assert smart(smart_status={"passed": True}, ata_smart_attributes={"table": [attr(5, 0)]})[0] == "good"
assert smart(smart_status={"passed": True}, ata_smart_attributes={"table": [attr(5, 3)]})[0] == "warning"
assert smart(smart_status={"passed": True}, ata_smart_attributes={"table": [attr(197, 8)]})[0] == "bad"
assert smart(smart_status={"passed": False})[0] == "bad"
assert smart(smart_status={"passed": True}, nvme_smart_health_information_log={"media_errors": 2})[0] == "bad"
assert smart()[0] == "unknown" and c.parse_health("kaputt")[0] == "unknown"

assert c.parse_map("# Mapfile\n0x100 + 1\n0x0 0x100 +\n0x100 0x10 -\n0x110 0x20 *\n0x130 0x10 ?\n") == (0x100, 0x10, 0x30)
assert c.parse_map("") == (0, 0, 0)

with tempfile.TemporaryDirectory() as root:
    folder = os.path.join(root, c.FOLDER, "a"); os.makedirs(folder)
    report = dict(key="k" * 16, mode="image", state="running", disk_bytes=int(500e9), disk_serial="S", disk="M", progress=.3)
    c.write_json(os.path.join(folder, c.REPORT), report)
    assert c.resumable(root, d[0]) is None, "without a map nothing can be continued"
    open(os.path.join(folder, c.MAP), "w").close()
    assert c.resumable(root, d[0])[1]["progress"] == .3 and c.resumable(root, d[1]) is None
    c.write_json(os.path.join(folder, c.REPORT), dict(report, state="done")); assert c.resumable(root, d[0]) is None

# Reporter against a small fake server: create, update, deleted meanwhile, locked out.
calls, mode = [], {"locked": False, "gone": False}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def go(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}"); calls.append((self.command, self.path.split("?")[0].rsplit("/", 1)[-1], body))
        code, out = 200, {"id": "r1", "items": []}
        if "auth-with-password" in self.path: code, out = (400, {}) if mode["locked"] else (200, {"token": "t", "record": {"id": "s", "location": "l"}})
        elif self.command == "PATCH" and mode["gone"]: code, out = 404, {}; mode["gone"] = False
        elif mode["locked"]: code, out = 403, {}
        self.send_response(code); self.end_headers(); self.wfile.write(json.dumps(out).encode())
    do_GET = do_POST = do_PATCH = go
server = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=server.serve_forever, daemon=True).start()
states = []
r = c.Reporter({"server": "http://127.0.0.1:%d" % server.server_port, "username": "u", "password": "p", "location": "Erlangen"}, lambda ok, text: states.append((ok, text)))
job = dict(key="k" * 16, state="running", progress=.1, synced=False, started=1)
r.push(job); r.step(); assert not r.pending and calls[-1][0] == "POST" and calls[-1][2]["location"] == "" and "synced" not in calls[-1][2]
r.push(dict(job, progress=.2)); r.step(); assert calls[-1][0] == "PATCH" and "key" not in calls[-1][2]
r.owner = "n"; r.push(dict(job, progress=.25)); r.step(); assert calls[-1][0] == "PATCH" and calls[-1][2]["location"] == "n", "the report moves to the location that took the computer"
mode["gone"] = True; r.push(dict(job, progress=.3)); r.step(); r.step(); assert not r.pending and calls[-1][0] == "POST", "a deleted report is created again"
mode["locked"] = True; r.token = None; r.push(dict(job, state="done")); r.step(); assert r.pending and states[-1][0] is False and "gesperrt" in states[-1][1]
server.shutdown(); r.token = None; server.server_close(); r.step(); assert r.pending and states[-1] == (False, "Kein Internet")

# APFS: which volumes count, the packing methods of macOS, and a real image made by this Mac
vol = lambda name, role="", locked=False: dict(name=name, role=role, encrypted=locked)
assert [v["name"] for v in c.user_volumes([vol("Macintosh HD", "System"), vol("Daten", "Data"), vol("Preboot", "Preboot"), vol("Fotos", "", True)])] == ["Daten", "Fotos"]
assert [v["name"] for v in c.user_volumes([vol("Macintosh HD", "System")])] == ["Macintosh HD"]
if sys.platform == "darwin":
    import ctypes, io, random, subprocess, unicodedata, zlib
    lib = ctypes.CDLL("/usr/lib/libcompression.dylib"); pack = lib.compression_encode_buffer; pack.restype = ctypes.c_size_t; pack.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_int]
    def packed(data, kind): room = ctypes.create_string_buffer(2 * len(data) + 4096); n = pack(room, len(room), data, len(data), None, kind); return room.raw[:n]
    text, program = open(c.__file__, "rb").read()[:65536], open("/bin/ls", "rb").read()[:65536]; noise = random.Random(1).randbytes(65536)
    for data in (text, program, noise, bytes(65536), b"abc" * 5000, text[:300]):
        assert c.unpack_chunk(12, packed(data, 0x801), len(data)) == data and c.unpack_chunk(8, packed(data, 0x900), len(data)) == data and c.unpack_chunk(4, zlib.compress(data), len(data)) == data
    assert c.unpack_chunk(4, b"\xff" + noise, 65536) == c.unpack_chunk(8, b"\x06" + noise, 65536) == c.unpack_chunk(12, b"\xff" + noise, 65536) == noise
    with tempfile.TemporaryDirectory() as t:
        files = {"Users/jürgen/leer.txt": b"", "Users/jürgen/groß.bin": noise * 20, "Users/jürgen/Was? Ja: a.txt": b"hallo", **{f"viele/{i}.txt": str(i).encode() * i for i in range(400)}}
        for name, data in files.items(): f = os.path.join(t, "q", name); os.makedirs(os.path.dirname(f), exist_ok=True); open(f, "wb").write(data)
        subprocess.run(["hdiutil", "create", "-quiet", "-fs", "APFS", "-volname", "Kunde", "-srcfolder", t + "/q", "-format", "UDRO", t + "/a.dmg"], check=True)
        subprocess.run(["hdiutil", "convert", "-quiet", t + "/a.dmg", "-format", "UDTO", "-o", t + "/a.cdr"], check=True)
        raw = bytearray(open(t + "/a.cdr", "rb").read()); raw = raw[raw.index(b"NXSB") - 32:]
        def read(data):
            open(t + "/roh", "wb").write(data); found = {}
            with c.Apfs(t + "/roh") as box:
                assert [v["name"] for v in box.volumes] == ["Kunde"]; box.open(box.volumes[0])
                for f in box.files():
                    out = io.BytesIO()
                    try:
                        if box.copy(f, out): found[unicodedata.normalize("NFC", f[0])] = out.getvalue()
                    except ValueError: pass
                return found, box.broken
        found, broken = read(raw); assert not broken and all(found.get(n) == d for n, d in files.items()), [n for n in files if found.get(n) != files[n]][:3]
        # one destroyed node of the file tree: the rest is still found and the damage is reported
        for at in range(4096, len(raw), 4096):
            if raw[at + 24:at + 32] == bytes((3, 0, 0, 0, 14, 0, 0, 0)) and raw[at + 34:at + 36] == b"\0\0" and int.from_bytes(raw[at + 36:at + 40], "little") > 20: raw[at + 200:at + 240] = bytes(40); break
        found, broken = read(raw); assert broken and 50 < len(found) < len(files) + 5, (broken, len(found))
assert c.safe_name("/Users/../Was? Ja: 1.txt/a. ") == "Users/Was_ Ja_ 1.txt/a"

# all ways to read a disk: which ones run, when they repeat, what happens when the disk disappears
class FakeTarget:
    name = "Ziel"; free = 10**13; part = type("P", (), {"fstype": "exfat"})
    def __init__(self, root): self.root = root
def rescue(gains, code=lambda n: 0, mode="image", **patch):
    """`gains`: bytes each reading attempt adds. Returns (job, options of every attempt)."""
    with tempfile.TemporaryDirectory() as root:
        disk = c.parse_disks(lsblk)[0]; job = c.Job(disk, FakeTarget(root), mode, "4711", lambda j: None); seen = []; left = list(gains)
        def watch(cmd, update):
            seen.append(cmd); job.report["rescued_bytes"] += left.pop(0) if left and cmd[0] == "ddrescue" else 0; return code(len(seen)), patch.get("error", "")
        job._watch, job.protect, job._read_map, job._patient = watch, lambda: None, lambda m: None, lambda: None
        job._restart, job._target_gone, job._single_files = lambda: seen.append("restart"), lambda e: False, lambda i: ""
        job._connected = patch.get("connected", lambda: True); job._find_again = patch.get("find", lambda: seen.append("again")); job._mount = lambda *a: False
        c.SOURCE_MOUNT = os.path.join(root, "quelle"); job._run(); return job, [x if isinstance(x, str) else x for x in seen]
full = int(500e9)
job, seen = rescue([full]); assert job.report["state"] == "done" and len(seen) == 1 and job.report["message"] == "Vollständig gerettet.", "a healthy disk needs one way"
job, seen = rescue([full - 512]); assert len(seen) == len(c.WAYS) + 1 and "restart" in seen and "512 Byte" in job.report["message"] and "Alle 6 Wege" in job.report["message"] and job.report["bad_bytes"] == 512
job, seen = rescue([full - 9000, 0, 0, 1000]); assert len([x for x in seen if x != "restart"]) == 6 + 4, "a successful round is followed by another one"
job, seen = rescue([]); assert job.report["state"] == "failed" and "Labor" not in job.report["message"] and "labor" in job.report["message"]
job, seen = rescue([1000, 5000, full - 6000], code=lambda n: 1 if n == 1 else 0, connected=lambda: False); assert seen[1] == "again" and "-R" in seen[2] and job.report["state"] == "done", "goes on by itself, from the other side"
job, seen = rescue([1000], code=lambda n: 1, connected=lambda: False); assert job.report["state"] == "done" and seen.count("again") == 6 * 4, "a disk that keeps disappearing does not loop forever"
job, seen = rescue([1000], code=lambda n: 1, error="kaputt"); assert job.report["state"] == "failed" and len(seen) == 1, "a real error of ddrescue is shown at once"
job, seen = rescue([full], mode="files"); assert job.mode == "image" and job.report["state"] == "done", "an APFS container that cannot be read leads to the whole disk"
ntfs = json.loads(lsblk); ntfs["blockdevices"][3]["children"][1]["fstype"] = "ntfs"; keep, lsblk = lsblk, json.dumps(ntfs)
job, seen = rescue([full], mode="files"); assert job.mode == job.report["mode"] == "image" and job.report["state"] == "done", "a damaged file system leads to the whole disk"
lsblk = keep

# setup assistant: displays, resolutions, remembered settings
x = c.parse_screens("""Screen 0: minimum 320 x 200, current 2560 x 1600, maximum 8192 x 8192
HDMI-1 disconnected (normal left inverted right x axis y axis)
   800x600 60.00
eDP-1 connected primary 2560x1600+0+0 (normal left inverted right x axis y axis) 286mm x 179mm
   2560x1600     59.99*+  48.00
   1920x1200     60.00
   1920x1080     60.00
   1280x800      60.00
   640x480       60.00
DP-1 connected 1024x768+0+0
   1024x768      60.00*
""")
assert [s["name"] for s in x] == ["eDP-1", "DP-1"] and x[0]["best"] == x[0]["current"] == (2560, 1600)
assert c.useful_modes(x[0]) == [(2560, 1600), (1920, 1200), (1920, 1080), (1280, 800)] and c.useful_modes(x[0], 3) == [(2560, 1600), (1920, 1200), (1280, 800)], "same shape first"
assert c.useful_modes(x[1]) == [(1024, 768)] and c.aspect((1366, 768)) == "16:9" and c.fitting_size(1600) == 1.6 and c.fitting_size(1080) == 1.2 and c.fitting_size(800) == 1.0 and c.parse_screens("") == []
with tempfile.TemporaryDirectory() as d:
    assert c.load_settings(d) == c.DEFAULTS and c.load_settings(d)["screens"] is not c.DEFAULTS["screens"]
    open(os.path.join(d, c.SETTINGS), "w").write('{"theme": "light", "keyboard": 99, "size": 3, "screens": {"Mac · eDP-1": [1920, 1200], "x": ["a", 1]}}')
    s = c.load_settings(d); assert (s["theme"], s["keyboard"], s["size"], s["screens"]) == ("light", 0, None, {"Mac · eDP-1": [1920, 1200]}), "wrong values are ignored"
    assert c.save_settings(d, s, boot=os.path.join(d, "none")) is False and c.load_settings(d) == s
    open(os.path.join(d, c.SETTINGS), "w").write("[]"); assert c.load_settings(d) == c.DEFAULTS

# remote control: only exactly the chosen disks, orders of an earlier start are refused, every order is carried out once
class Part2:
    def __init__(s, disk, path, fstype, size): s.disk, s.path, s.fstype, s.bytes, s.label = disk, path, fstype, size, "Ziel"
class Disk2:
    usb = True; kind = "SSD"; formats = "exFAT"
    def __init__(s, path, serial, fstype): s.path, s.serial, s.name, s.bytes = path, serial, "Platte " + serial, 10**12; s.parts = [Part2(s, path + "1", fstype, 10**12)]; s.readable_parts = s.parts
two = [Disk2("/dev/sda", "A", "apfs"), Disk2("/dev/sdb", "B", "exfat")]
view = c.overview(two, {"/dev/sda": ("bad", "defekt")}, None); assert view["job"] is None and [d["health"] for d in view["disks"]] == ["bad", "unknown"] and [t["path"] for t in view["targets"]] == ["/dev/sdb1"]
want = dict(source=view["disks"][0], target=view["targets"][0]); assert c.chosen(want, two)[1].path == "/dev/sdb1"
for wrong in (dict(want, source=dict(view["disks"][0], serial="X")), dict(want, target=dict(view["targets"][0], bytes=1)), dict(want, source=view["disks"][1])):
    try: c.chosen(wrong, two); assert False, "wrong disk accepted"
    except RuntimeError: pass
class Link:
    central = {}
    token, stick, location, owner, label = "t", "s", "l", "", "Theke"; access = {"location": "Erlangen"}; wake = threading.Event(); log = []; orders = []
    def call(s, method, path, body=None):
        s.log.append((method, path.split("?")[0].split("/api/collections/")[1], body))
        if method == "GET": return {"items": s.orders if "commands" in path else []}
        return {"id": "m", "location": s.owner}
link = Link(); turned = []; acted = []; far = c.Remote(link, lambda: view, lambda *order: acted.append(order), lambda on: turned.append(on)); link.orders = [dict(id="1", session="alt", action="poweroff"), dict(id="2", session=far.session, action="stop", data=None, location="n")]
assert far.step() == 4 and link.owner == "n" and turned[0] is True; link.orders = []; assert [o[0] for o in acted] == ["stop"]; acted[0][2](True, "gut"); time.sleep(.3)
assert {x[2]["state"] for x in link.log if x[0] == "PATCH" and "commands" in x[1]} == {"failed", "done"} and sum(x[0] == "PATCH" and "machines" in x[1] for x in link.log) == 1, "unchanged state is not sent again at once"
assert next(x[2] for x in link.log if x[0] == "PATCH" and "machines" in x[1])["location"] == "", "every start begins without a location"
link.owner, view = "", dict(view, job=dict(key="k", title="Kunde", state="running")); link.log.clear(); far.show(); shown = link.log[-1][2]; assert shown["data"]["job"]["title"] == "" and "location" not in shown and shown["data"]["stick"] == "Theke"
link.owner = "n"; far.sent = None; far.show(); assert link.log[-1][2]["data"]["job"]["title"] == "Kunde"

# Encrypted disks: what a password opened is nested in lsblk; the outer area stays known and protected
nested = {"blockdevices": [{"path": "/dev/sda", "type": "disk", "size": 10**12, "serial": "S", "model": "M", "children": [
    {"path": "/dev/sda1", "type": "part", "fstype": "vfat", "size": 10**8}, {"path": "/dev/sda2", "type": "part", "fstype": "BitLocker", "size": 9 * 10**11, "children": [{"path": "/dev/mapper/osstudio-sda2", "type": "crypt", "fstype": "ntfs", "label": "Windows", "size": 9 * 10**11}]},
    {"path": "/dev/sda3", "type": "part", "parttype": "53746F72-6167-11AA-AA11-00306543ECAC", "size": 5 * 10**10}]}]}
d = c.parse_disks(json.dumps(nested))[0]; assert [p.path for p in d.readable_parts] == ["/dev/mapper/osstudio-sda2"] and d.parts[1].outer.path == "/dev/sda2" and d.parts[2].fstype == "CoreStorage" and c.locked(d) == ["FileVault"]
calls = []; real_run = c.run
def fake(*a, **k): calls.append((a, k.get("data"))); return (2 if k.get("data") == "falsch" else 0), "", ""
c.run = fake; c.protect(d); assert [a[2] for a, _ in calls] == ["/dev/sda", "/dev/sda2", "/dev/sda1", "/dev/mapper/osstudio-sda2", "/dev/sda3"]
calls.clear(); c.close_locks(d); assert calls[0][0] == ("cryptsetup", "close", "osstudio-sda2") and [p.fstype for p in d.parts] == ["vfat", "BitLocker", "CoreStorage"]
calls.clear()
try: c.unlock(d, "falsch"); assert False
except RuntimeError as e: assert "stimmt nicht" in str(e) and not c.SECRETS
assert calls[0][0][1] == "--setro", "protected before anything is opened"
assert c.unlock(d, "123456" * 8) == 2 and c.SECRETS == ["-".join(["123456"] * 8)] and all("123456" not in " ".join(a) for a, _ in calls), "a password never appears in a command line"
c.forget(); assert not c.SECRETS and not c.KEYS; c.run = real_run
assert c.tidy("abcd-1234-efgh-5678-ijkl-9012") == "ABCD-1234-EFGH-5678-IJKL-9012" and c.tidy(" Mein Passwort ") == " Mein Passwort "

# Only some folders: the usual ones of every user, and no folder twice
with tempfile.TemporaryDirectory() as root:
    for f in ("Users/Anna/Pictures/Urlaub", "Users/Anna/OneDrive - Firma/Bilder", "Users/Ben/Bilder", "Users/Ben/Documents/Pictures", "Users/Ben/AppData/Local/Microsoft/Outlook", "Windows/Pictures", "DCIM/100"): os.makedirs(os.path.join(root, f))
    os.symlink(os.path.join(root, "Users/Anna"), os.path.join(root, "Users/Alle")); names = c.folders_in(root)
    assert c.group_folders(names, {"pictures"}) == ["DCIM", "Users/Anna/OneDrive - Firma/Bilder", "Users/Anna/Pictures", "Users/Ben/Bilder"] and c.group_folders(names, {"mail"}) == ["Users/Ben/AppData/Local/Microsoft/Outlook"]
    assert c.picked({"groups": ["documents"], "paths": [["v", "Users/Ben/Documents/Pictures"], ["andere", "Windows"]]}, "v", names) == ["Users/Ben/Documents"] and c.picked(None, "v", names) is None and c.picked({"paths": [["v", ""]]}, "v", names) == [""]
    assert c.picked({"paths": [["v", ""], ["v", "Users"]]}, "v", names) == [""] and c.whole(["a b", "a", "a/b", "ab"]) == ["a", "a b", "ab"]

# Deleting earlier rescues: only the chosen folders with the right key, only on the drive with that name; others are never opened for writing
with tempfile.TemporaryDirectory() as root:
    c.TARGET_MOUNT = root; mounts = []; real_run, real_ismount = c.run, os.path.ismount; mounted = set(); os.path.ismount = lambda p: p in mounted
    def fake(*a, **k):
        if a[0] == "mount": mounts.append((a[5], a[4].split(",")[0])); mounted.add(a[6])
        if a[0] == "umount": mounted.discard(a[1])
        return 0, "", ""
    c.run = fake
    class P: 
        def __init__(s, path, label): s.path, s.label, s.fstype, s.disk, s.bytes = path, label, "exfat", None, 10**12
    class DD:
        def __init__(s, *parts): s.parts, s.name = parts, "Platte"
    drives = [DD(P("/dev/sdb1", "Sicherung")), DD(P("/dev/sdc1", "Andere"))]
    def put(dev, name, key, started): f = os.path.join(root, dev, c.FOLDER, name); os.makedirs(os.path.join(f, "dateien")); open(os.path.join(f, c.IMAGE), "wb").write(b"x" * 1000); open(os.path.join(f, "dateien", "a"), "w").write("a"); c.write_json(os.path.join(f, c.REPORT), dict(key=key, title=name, state="done", started=started)); return f
    one, two_, other = put("sdb1", "eins", "k1", 1), put("sdb1", "zwei", "k2", 2), put("sdc1", "fremd", "k1", 3); own = os.path.join(root, "sdb1", c.FOLDER, "eigenes"); os.makedirs(own)
    listed = c.earlier(drives); assert [x["title"] for x in listed] == ["fremd", "zwei", "eins"] and listed[0]["bytes"] > 1000 and {m for _, m in mounts} == {"ro"} and not mounted
    mounts.clear(); assert c.delete_earlier(drives, "Sicherung", ["k1", "fehlt"]) == {"k1"} and not os.path.exists(one) and os.path.exists(two_) and os.path.exists(other) and os.path.isdir(own)
    assert mounts == [("/dev/sdb1", "ro"), ("/dev/sdb1", "rw")] and not mounted
    mounts.clear(); assert c.delete_earlier(drives, "Sicherung", ["fehlt"]) == set() and mounts == [("/dev/sdb1", "ro")]
    c.run, os.path.ismount = real_run, real_ismount

# Virus scanner: comes from the stick, works without internet, and says honestly how old its list is
with tempfile.TemporaryDirectory() as root:
    V = c.VirusScan; keep = V.SUPPLY, V.LISTS, V.installed, V._call, c.online, c.run, c.read_file; calls, here = [], [False]; V.SUPPLY, V.LISTS = root + "/s", root + "/l"
    try:
        V.installed = staticmethod(lambda: here[0]); assert not V.ready() and V.list_date() is None
        os.makedirs(root + "/s/pakete"); os.makedirs(root + "/s/liste"); open(root + "/s/pakete/clamav.pkg.tar.zst", "w").close(); assert V.ready()
        def made(days): open(root + "/s/liste/daily.cvd", "w").write(time.strftime("ClamAV-VDB:%d ", time.localtime(time.time() - days * 86400)) + ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][time.localtime(time.time() - days * 86400).tm_mon - 1] + time.strftime(" %Y 06-28 +0000:28220:1", time.localtime(time.time() - days * 86400)))
        def call(self, cmd, **k): calls.append(cmd); here[0] = here[0] or cmd[0] == "pacman"; return 0, ""
        V._call, c.run, c.read_file = call, lambda *a, **k: (0, "", ""), lambda *a: "MemTotal: 2963000 kB"
        def scan(internet): calls.clear(); c.online = lambda: internet; t = V(None, False, "t", lambda t: None); t._scanner(); return t.report["data"]
        made(2); d = scan(None); assert [x[:2] for x in calls] == [["pacman", "-U"]] and not d["results"] and d["facts"] == [["Virenliste vom", time.strftime("%d.%m.%Y", time.localtime(time.time() - 2 * 86400))]], (calls, d)
        assert os.path.islink(root + "/l/daily.cvd"); made(45); d = scan(None); assert not calls and d["results"][0][1] == "warning"
        scan("WLAN"); assert calls == [["timeout", "600", "freshclam", "--stdout"]]
    finally: V.SUPPLY, V.LISTS, V.installed, V._call, c.online, c.run, c.read_file = keep[0], keep[1], staticmethod(keep[2]), keep[3], keep[4], keep[5], keep[6]
# A program that ignores the polite stop still ends
t = c.Task("t", lambda t: None); t._work = lambda: t._call([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGINT, signal.SIG_IGN); print('da', flush=True); time.sleep(60)"], line=lambda x: t.stop()); a = time.time(); t._run()
assert t.report["state"] == "stopped" and time.time() - a < 15

# Putting files back: right folders, nothing replaced, old system left behind, second run copies nothing twice
import contextlib
with tempfile.TemporaryDirectory() as root:
    old, new = root + "/alt/OS-Studio-Rettung/r/Dateien/Windows", root + "/neu"; folder = root + "/alt/OS-Studio-Rettung/r"
    def put(path, text, when=1_700_000_000): os.makedirs(os.path.dirname(path), exist_ok=True); open(path, "w").write(text); os.utime(path, (when, when))
    def tree(top): return {os.path.relpath(os.path.join(d, n), top): open(os.path.join(d, n)).read() for d, _, names in os.walk(top) for n in names}
    for path, text in {"Users/anna/Desktop/a.txt": "A", "Users/anna/Desktop/desktop.ini": "x", "Users/anna/Documents/Brief.txt": "neu", "Users/anna/Documents/gleich.txt": "G", "Users/anna/Documents/My Pictures/p.jpg": "P", "Users/anna/Pictures/2020/b.jpg": "B", "Users/anna/OneDrive - Firma/Documents/o.txt": "O",
                       "Users/anna/AppData/Roaming/Thunderbird/post": "M", "Users/anna/AppData/Local/x": "x", "Users/anna/Projekte/p.txt": "PP", "Users/anna/NTUSER.DAT": "x", "Users/Public/Documents/x": "x", "Users/ben/Music/m.mp3": "MM", "Daten/d.txt": "D", "Windows/System32/x": "x", "Program Files/x": "x"}.items(): put(f"{old}/{path}", text)
    put(new + "/Users/Anna Neu/Dokumente/brief.txt", "alt"); put(new + "/Users/Anna Neu/Dokumente/gleich.txt", "G"); put(new + "/Users/Anna Neu/NTUSER.DAT", "x")
    assert [n for n, _ in c.people(old)] == ["anna", "ben"] and set(c.groups_of(old + "/Users/anna")) == {"desktop", "documents", "pictures", "mail"}
    keep = c._with_rescue; c._with_rescue = lambda part, key, use: use(folder)
    try:
        who = c.owners(None, "k"); assert [(o["name"], o["rest"]) for o in who] == [("anna", True), ("ben", False), ("Andere Ordner", True)] and who[1]["groups"] == ["music"], who
        def back(groups, wanted=(0, 2)):
            t = c.Restore(type("P", (), dict(path=root)), "k", None, dict(part=root, home="Users/Anna Neu", name="Anna Neu", system="Windows"), [who[i]["id"] for i in wanted], groups, "t", lambda t: None); t._copy(folder, new, new + "/Users/Anna Neu"); return t
        t = back(["desktop", "documents", "pictures", "mail", c.REST]); got = {k[len("Users/Anna Neu/"):]: v for k, v in tree(new).items()}
        assert got == {"NTUSER.DAT": "x", "Desktop/a.txt": "A", "Dokumente/brief.txt": "alt", "Dokumente/Brief (gerettet).txt": "neu", "Dokumente/gleich.txt": "G", "Dokumente/o.txt": "O", "Dokumente/My Pictures/p.jpg": "P", "Pictures/2020/b.jpg": "B",
                       "Dokumente/Gerettete E-Mails/post": "M", "Dokumente/Gerettete Daten/Projekte/p.txt": "PP", "Dokumente/Gerettete Daten/Daten/d.txt": "D"}, got
        assert int(os.path.getmtime(new + "/Users/Anna Neu/Desktop/a.txt")) == 1_700_000_000 and not t.lost and "anna" not in json.dumps(t.report).casefold() and "Brief" not in json.dumps(t.report)
        before = tree(new); t = back(["desktop", "documents", "pictures", "mail", c.REST]); assert tree(new) == before and all("0 Dateien kopiert" in x[2] for x in t.report["data"]["results"]), t.report
        try: back(["music"], (0,)); assert False
        except RuntimeError as e: assert "nichts vorhanden" in str(e)
        # The folder is a link to somewhere else: it is not followed
        os.symlink(root + "/woanders", new + "/Users/Anna Neu/Music"); os.makedirs(root + "/woanders"); back(["music"], (1,)); assert not os.listdir(root + "/woanders") and tree(new)["Users/Anna Neu/Music (gerettet)/m.mp3"] == "MM"
        # Interrupted in the middle: no half file stays behind
        put(old + "/Users/ben/Music/gross.mp3", "x" * 1000); real_check = c.Restore.check; n = [0]
        def check(self): n[0] += 1; self.stopping = n[0] > 3; real_check(self)
        c.Restore.check = check
        try: back(["music"], (1,)); assert False
        except c.Stopped: pass
        finally: c.Restore.check = real_check
        assert not [x for x in tree(new) if "osstudio" in x]
    finally: c._with_rescue = keep
# Rights on Windows: the person and the system, nobody else; what is only for the home itself is not handed down
import struct
sid = lambda *s: struct.pack("<BB", 1, len(s)) + (5).to_bytes(6, "big") + b"".join(struct.pack("<I", x) for x in s)
ace = lambda flags, who: struct.pack("<BBHI", 0, flags, 8 + len(who), 0x1F01FF) + who
me, system, all_ = sid(21, 1, 2, 3, 1001), sid(18), sid(11); aces = [ace(3, system), ace(3, me), ace(0, all_)]; body = b"".join(aces)
home = struct.pack("<BBHIIII", 1, 0, 0x8004, 20, 32, 0, 44) + system * 2 + struct.pack("<BBHHH", 2, 0, 8 + len(body), 3, 0) + body
folder, file = c.windows_rights(home); assert folder[20:20 + len(me)] == me and folder.endswith(ace(0x13, system) + ace(0x13, me)) and file.endswith(ace(0x10, system) + ace(0x10, me)) and all_ not in file
assert c.windows_rights(folder) == (folder, file) and c.windows_rights(b"") is None and c.windows_rights(home[:50]) is None
P = lambda disk, kind, label="": type("P", (), dict(disk=disk, fstype=kind, label=label))
D = lambda path, *kinds: (lambda d: (setattr(d, "parts", [P(d, k) for k in kinds]), d)[1])(type("D", (), dict(path=path)))
src = D("/dev/sdb", "exfat"); hold = src.parts[0]
assert not c.Restore.problem(D("/dev/sda", "vfat", "ntfs"), hold) and not c.Restore.problem(D("/dev/sda", "BitLocker"), hold) and "Mac" in c.Restore.problem(D("/dev/sda", "apfs"), hold) and c.Restore.problem(src, hold) and "Kein Windows" in c.Restore.problem(D("/dev/sda"), hold)
stick = D("/dev/sdc", "ntfs"); stick.parts[0].label = "RESCUE1304"; assert "Stick" in c.Restore.problem(stick, hold)

# Load test: phases in turn, faults and heat in the report, and a breakdown is noticed at the next start
keep = c.Stress._call, c.temperature, c.throttled, c.hardware_errors, c.charge, c.plugged_in; notes, calls = [], []
try:
    slow = iter([0, 3]); c.throttled = lambda: next(slow); c.hardware_errors = lambda: 0; heat = iter([60, 97, 80] + [80] * 99); c.temperature = lambda: next(heat); c.charge = lambda: None
    def call(self, cmd, update): calls.append(cmd); self.begin -= 400; update(); return (2, "stress-ng: fail: bit error") if "--vm" in cmd and "--cpu" not in cmd else (0, "")
    c.Stress._call = call; t = c.Stress("4711", lambda t: None, [["Modell", "X"]], 1200, notes.append); t._run(); r = t.report; found = {x[0]: x for x in r["data"]["results"]}
    assert r["state"] == "done" and "Fehler" in r["message"] and found["Arbeitsspeicher"][1] == "bad" and found["Prozessor"][1] == "good" and found["Temperatur"][1] == "warning" and "97 °C" in found["Temperatur"][2] and "gebremst" in found["Temperatur"][2], r
    assert len(calls) == 3 and notes[0]["state"] == "running" and notes[-1]["state"] == "done" and notes[1]["warm"] == 60 and notes[1]["seconds"] >= 400
    with tempfile.TemporaryDirectory() as boot:
        os.makedirs(boot + "/osstudio/berichte"); c.write_json(f"{boot}/osstudio/berichte/{r['key']}.json", notes[1]); k = c.kept_reports(boot)[0]; assert k["news"] and k["state"] == "failed" and "mindestens 6 Minuten" in k["message"] and "60 °C" in k["data"]["results"][-1][2], k
        c.write_json(f"{boot}/osstudio/berichte/{r['key']}.json", notes[-1]); assert "news" not in c.kept_reports(boot)[0]
    c.throttled = lambda: 0; c.charge = lambda: 5; c.plugged_in = lambda: False; t = c.Stress("x", lambda t: None, [], 1200); t._run(); assert t.report["state"] == "failed" and "Akku" in t.report["message"]
finally: c.Stress._call, c.temperature, c.throttled, c.hardware_errors, c.charge, c.plugged_in = keep
assert c.span(59) == "59 Sekunden" and c.span(3600) == "60 Minuten" and c.span(4 * 3600) == "4 Std." and c.span(7500) == "2 Std. 5 Min."

# network target: name and paths, and refusing an incomplete address without touching the system
nt = c.NetworkTarget("smb", "10.0.0.1/", "backups/", "Werkstatt", "ute", "geheim")
assert nt.name == "10.0.0.1/backups/Werkstatt" and nt.root.endswith("/netz/Werkstatt") and nt.base.endswith("/netz")
nt2 = c.NetworkTarget("smb", "", "", "", "", "");
try: nt2.mount(); raise SystemExit("mount should refuse an empty address")
except RuntimeError as e: assert "Adresse" in str(e)

# self-update: newer version is offered, a wrong checksum is refused, a good one is written to the stick
import base64 as _b64
assert c.version_newer("1.29.0", "1.28.0") and not c.version_newer("1.28.0", "1.28.0") and c.version_newer("1.28.1", "1.28.0")
files = {"rettung.py": _b64.b64encode(b"print(1)").decode(), "rettung_core.py": _b64.b64encode(b"x=1").decode()}
good = {"version": "1.29.0", "files": files, "sha256": c.update_checksum(files)}
with tempfile.TemporaryDirectory() as boot:
    os.makedirs(os.path.join(boot, "osstudio"))
    real = c.run; c.run = lambda *a, **k: (0, "", "")      # pretend remount succeeds; writable_stick then just writes files
    try:
        assert c.apply_program_update(good, boot) == "1.29.0"
        assert open(os.path.join(boot, "osstudio", "rettung.py"), "rb").read() == b"print(1)"
        try: c.apply_program_update(dict(good, sha256="0" * 64), boot); raise SystemExit("bad checksum should be refused")
        except RuntimeError as e: assert "Prüfsumme" in str(e)
        try: c.apply_program_update({"version": "1.29", "files": {"evil.sh": _b64.b64encode(b"x").decode(), "rettung.py": files["rettung.py"], "rettung_core.py": files["rettung_core.py"]}, "sha256": ""}, boot); raise SystemExit("unexpected file should be refused")
        except RuntimeError as e: assert "unerwartete" in str(e) or "Prüfsumme" in str(e)
    finally: c.run = real
calls2 = []
up = c.program_update(lambda m, p: (calls2.append(p), {"items": [good]})[1], "1.28.0"); assert up and up["version"] == "1.29.0"
none = c.program_update(lambda m, p: {"items": [good]}, "1.29.0"); assert none is None

print("Rettungsprogramm: alle Prüfungen bestanden")
