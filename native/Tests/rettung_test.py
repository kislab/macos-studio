#!/usr/bin/env python3
"""Checks of the rescue stick's program logic (runs anywhere): python3 native/Tests/rettung_test.py"""
import json, os, sys, tempfile, threading, http.server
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
assert d[1].name == "WD Elements" and d[0].kind == "Mac" and not d[0].readable_parts
usable, hints = c.targets(d, d[0])
assert [p.path for p in usable] == ["/dev/sdb2"] and len(hints) == 1 and "FAT32" in hints[0]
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
r.push(job); r.step(); assert not r.pending and calls[-1][0] == "POST" and calls[-1][2]["location"] == "l" and "synced" not in calls[-1][2]
r.push(dict(job, progress=.2)); r.step(); assert calls[-1][0] == "PATCH" and "key" not in calls[-1][2]
mode["gone"] = True; r.push(dict(job, progress=.3)); r.step(); r.step(); assert not r.pending and calls[-1][0] == "POST", "a deleted report is created again"
mode["locked"] = True; r.token = None; r.push(dict(job, state="done")); r.step(); assert r.pending and states[-1][0] is False and "gesperrt" in states[-1][1]
server.shutdown(); r.token = None; server.server_close(); r.step(); assert r.pending and states[-1] == (False, "Kein Internet")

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
assert c.useful_modes(x[1]) == [(1024, 768)] and c.aspect((1366, 768)) == "16:9" and c.fitting_size(1600) == 1.6 and c.parse_screens("") == []
with tempfile.TemporaryDirectory() as d:
    assert c.load_settings(d) == c.DEFAULTS and c.load_settings(d)["screens"] is not c.DEFAULTS["screens"]
    open(os.path.join(d, c.SETTINGS), "w").write('{"theme": "light", "keyboard": 99, "size": 3, "screens": {"Mac · eDP-1": [1920, 1200], "x": ["a", 1]}}')
    s = c.load_settings(d); assert (s["theme"], s["keyboard"], s["size"], s["screens"]) == ("light", 0, None, {"Mac · eDP-1": [1920, 1200]}), "wrong values are ignored"
    assert c.save_settings(d, s, boot=os.path.join(d, "none")) is False and c.load_settings(d) == s
    open(os.path.join(d, c.SETTINGS), "w").write("[]"); assert c.load_settings(d) == c.DEFAULTS
print("Rettungsprogramm: alle Prüfungen bestanden")
