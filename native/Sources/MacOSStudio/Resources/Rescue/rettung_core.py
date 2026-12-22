"""OSStudio Revive – disk logic, ddrescue/rsync jobs and reports. No GUI code, so it can be tested anywhere.

Rules: the source disk is switched to read-only before anything touches it, nothing is ever formatted,
and reports contain facts about the job only, never customer files or file names."""
from __future__ import annotations
import json, os, re, secrets, shutil, signal, subprocess, threading, time
import urllib.error, urllib.parse, urllib.request

BOOT = "/run/archiso/bootmnt"
TARGET_MOUNT = "/mnt/osstudio-ziel"
SOURCE_MOUNT = "/mnt/osstudio-quelle"
FOLDER = "OS-Studio-Rettung"
IMAGE, MAP, REPORT = "festplatte.dmg", "festplatte.map", "bericht.json"
WRITABLE = {"exfat": "exFAT", "ntfs": "NTFS", "ext4": "ext4", "ext3": "ext3", "btrfs": "Btrfs", "xfs": "XFS"}
READABLE = {"ntfs", "hfsplus", "hfs", "exfat", "vfat", "ext2", "ext3", "ext4", "xfs", "btrfs"}
SKIP = ["/pagefile.sys", "/swapfile.sys", "/hiberfil.sys", "/$Recycle.Bin", "/System Volume Information", "/private/var/vm",
        "/.Trashes", "/.Spotlight-V100", "/.fseventsd", "/.DocumentRevisions-V100", "/proc", "/sys", "/dev", "/run", "/swapfile",
        "/.HFS+ Private Directory Data*", "/*HFS+ Private Data*", "/.journal", "/.journal_info_block"]


def run(*cmd, timeout=60):
    env = dict(os.environ, LC_ALL="C.UTF-8")
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=timeout, env=env, stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "Zeitlimit erreicht"
    except OSError as e:
        return 127, "", str(e)


def size(n):
    n = float(n or 0)
    for unit in ("Byte", "KB", "MB", "GB", "TB"):
        if n < 1000 or unit == "TB":
            return (f"{n:.0f} {unit}" if unit in ("Byte", "KB", "MB") or n >= 100 else f"{n:.1f} {unit}").replace(".", ",")
        n /= 1000


def duration(seconds):
    m = int(seconds // 60)
    if m < 1: return "unter 1 Minute"
    if m < 60: return f"etwa {m} Min."
    if m < 48 * 60: return f"etwa {m // 60} Std. {m % 60} Min."
    return f"etwa {m // 1440} Tage"


# ---------------------------------------------------------------- disks

class Disk:
    def __init__(self, d):
        self.path = d["path"]
        vendor, model = (d.get("vendor") or "").strip(), (d.get("model") or "").strip()
        self.name = (model if vendor == "ATA" or model.startswith(vendor) else f"{vendor} {model}").strip() or "Festplatte"
        self.serial = (d.get("serial") or "").strip()
        self.bytes = int(d.get("size") or 0)
        self.usb = d.get("tran") == "usb"
        self.sector = int(d.get("log-sec") or 512)
        self.parts = [Part(p, self) for p in (d.get("children") or []) if p.get("type") in ("part", "crypt", "lvm")]
        if d.get("fstype") and not self.parts:
            self.parts = [Part(d, self)]

    @property
    def kind(self):
        types = {p.fstype for p in self.parts}
        if types & {"apfs", "hfsplus"}: return "Mac"
        if types & {"ntfs", "BitLocker"}: return "Windows"
        if types & {"ext4", "btrfs", "xfs", "crypto_LUKS"}: return "Linux"
        return ""

    @property
    def readable_parts(self):
        return [p for p in self.parts if p.fstype in READABLE and p.bytes > 600_000_000]


class Part:
    def __init__(self, p, disk):
        self.path = p["path"]
        self.fstype = p.get("fstype") or ""
        self.label = (p.get("label") or "").strip()
        self.bytes = int(p.get("size") or 0)
        self.mounts = [m for m in (p.get("mountpoints") or []) if m]
        self.disk = disk


def parse_disks(text):
    """Disks from lsblk JSON, without the rescue stick itself, optical drives and memory devices."""
    found = []
    for d in json.loads(text).get("blockdevices", []):
        if d.get("type") != "disk" or re.match(r"/dev/(zram|loop|ram|sr|fd|nbd|mtd)", d.get("path", "")) or not int(d.get("size") or 0):
            continue
        def mounts(x):
            yield from (m for m in (x.get("mountpoints") or []) if m)
            for c in x.get("children") or []: yield from mounts(c)
        if any(m.startswith("/run/archiso") for m in mounts(d)):
            continue
        # Apple/eMMC boot areas are no disks of their own.
        if re.search(r"boot\d+$|rpmb$", d["path"]):
            continue
        found.append(Disk(d))
    return found


def disks():
    code, out, err = run("lsblk", "-J", "-b", "-o", "NAME,PATH,TYPE,SIZE,MODEL,VENDOR,SERIAL,TRAN,FSTYPE,LABEL,MOUNTPOINTS,LOG-SEC")
    if code != 0: raise RuntimeError(err or "Festplatten konnten nicht gelesen werden.")
    return parse_disks(out)


# ---------------------------------------------------------------- health

def parse_health(text):
    """(good|warning|bad|unknown, German explanation) from smartctl JSON."""
    try: d = json.loads(text)
    except ValueError: return "unknown", "Zustand nicht lesbar"
    facts, level = [], "good"
    passed = (d.get("smart_status") or {}).get("passed")
    if passed is False:
        level = "bad"; facts.append("Die Festplatte meldet selbst einen Defekt")
    raw = {a.get("id"): (a.get("raw") or {}).get("value", 0) for a in (d.get("ata_smart_attributes") or {}).get("table", [])}
    for number, name, limit in ((5, "ausgetauschte Sektoren", 50), (197, "unlesbare Sektoren", 1), (198, "nicht korrigierbare Sektoren", 1)):
        value = raw.get(number, 0)
        # Some makers pack several counters into the 48-bit value; only the low part counts sectors.
        value = value & 0xFFFFFFFF if isinstance(value, int) else 0
        if value > 0:
            facts.append(f"{value} {name}")
            level = "bad" if value >= limit else ("warning" if level == "good" else level)
    nvme = d.get("nvme_smart_health_information_log") or {}
    if nvme.get("critical_warning"): level = "bad"; facts.append("SSD meldet eine kritische Warnung")
    if nvme.get("media_errors"): level = "bad"; facts.append(f"{nvme['media_errors']} Lesefehler")
    if (nvme.get("percentage_used") or 0) >= 90:
        level = "warning" if level == "good" else level; facts.append(f"SSD zu {nvme['percentage_used']} % abgenutzt")
    if passed is None and not raw and not nvme: return "unknown", "Zustand nicht lesbar"
    hours = (d.get("power_on_time") or {}).get("hours")
    if level == "good": facts.append("Keine Auffälligkeiten")
    if hours: facts.append(f"{hours} Betriebsstunde{'' if hours == 1 else 'n'}")
    return level, " · ".join(facts)


def health(disk):
    result = ("unknown", "Zustand nicht lesbar")
    for extra in ([], ["-d", "sat"]) if disk.usb else ([],):
        code, out, _ = run("smartctl", "-j", "-a", *extra, disk.path, timeout=40)
        result = parse_health(out)
        if result[0] != "unknown": break
    return result


def machine():
    def read(name):
        try: return open("/sys/class/dmi/id/" + name).read().strip()
        except OSError: return ""
    vendor, product = read("sys_vendor").replace("Apple Inc.", "Apple"), read("product_name")
    return f"{vendor} {product}".strip()[:120]


# ---------------------------------------------------------------- target

class Target:
    """A mounted partition the rescued data goes to."""
    def __init__(self, part):
        self.part = part
        self.name = part.label or part.disk.name
        self.root = os.path.join(TARGET_MOUNT, os.path.basename(part.path))

    def mount(self):
        os.makedirs(self.root, exist_ok=True)
        if not os.path.ismount(self.root):
            kind = {"ntfs": "ntfs3"}.get(self.part.fstype, self.part.fstype)
            code, _, err = run("mount", "-t", kind, "-o", "rw,noatime", self.part.path, self.root)
            if code != 0:
                hint = " Bitte die Festplatte zuerst an ihrem eigenen Rechner richtig auswerfen." if self.part.fstype == "ntfs" else ""
                raise RuntimeError(f"„{self.name}“ lässt sich nicht beschreiben.{hint}\n{err.strip()}")
        probe = os.path.join(self.root, ".osstudio-test")
        try:
            with open(probe, "w") as f: f.write("x")
            os.remove(probe)
        except OSError as e: raise RuntimeError(f"„{self.name}“ ist schreibgeschützt oder voll. ({e.strerror})")

    @property
    def free(self):
        s = os.statvfs(self.root); return s.f_bavail * s.f_frsize

    def unmount(self):
        run("sync", timeout=600)
        if os.path.ismount(self.root): return run("umount", self.root, timeout=600)[0] == 0
        return True


def targets(all_disks, source):
    """(usable partitions, hints for drives that are connected but cannot be used)."""
    usable, hints = [], []
    for d in all_disks:
        if d.path == source.path: continue
        good = [p for p in d.parts if p.fstype in WRITABLE and p.bytes > 2_000_000_000]
        usable += good
        if not good:
            kinds = {p.fstype for p in d.parts}
            why = "ist für den Mac formatiert (APFS/Mac OS Extended)" if kinds & {"apfs", "hfsplus"} else \
                  "ist mit FAT32 formatiert, dort sind Dateien auf 4 GB begrenzt" if "vfat" in kinds else "ist nicht passend formatiert"
            hints.append(f"{d.name} ({size(d.bytes)}) {why}. Am Mac im Festplattendienstprogramm als ExFAT formatieren.")
    return usable, hints


def write_json(path, value):
    with open(path + ".neu", "w", encoding="utf-8") as f:
        json.dump(value, f, ensure_ascii=False, indent=1); f.flush(); os.fsync(f.fileno())
    os.replace(path + ".neu", path)


def saved_reports(root):
    base, found = os.path.join(root, FOLDER), []
    try: names = sorted(os.listdir(base))
    except OSError: return []
    for name in names:
        try:
            with open(os.path.join(base, name, REPORT), encoding="utf-8") as f: r = json.load(f)
            if isinstance(r, dict) and r.get("key"): found.append((os.path.join(base, name), r))
        except (OSError, ValueError): continue
    return found


def resumable(root, disk):
    """An unfinished image of exactly this disk on the target."""
    for folder, r in reversed(saved_reports(root)):
        if r.get("mode") == "image" and r.get("state") != "done" and r.get("disk_bytes") == disk.bytes \
           and r.get("disk_serial") == disk.serial and r.get("disk") == disk.name[:120] and os.path.exists(os.path.join(folder, MAP)):
            return folder, r
    return None


# ---------------------------------------------------------------- ddrescue map

def parse_map(text):
    """Bytes per state from a ddrescue mapfile: rescued, bad, and everything not finished yet."""
    total = {"+": 0, "-": 0, "open": 0}
    seen_status = False
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"): continue
        if not seen_status: seen_status = True; continue         # current position line
        parts = line.split()
        if len(parts) < 3: continue
        try: length = int(parts[1], 0)
        except ValueError: continue
        total[parts[2] if parts[2] in "+-" else "open"] += length
    return total["+"], total["-"], total["open"]


# ---------------------------------------------------------------- job

class Job:
    """One rescue. Runs in its own thread; `changed(job)` is called from there on every update."""
    def __init__(self, disk, target, mode, title, changed, health=("unknown", ""), resume=None):
        self.disk, self.target, self.mode, self.changed = disk, target, mode, changed
        self.stopping = False
        self.process = None
        self.speed = 0.0
        self.step = ""
        if resume:
            self.folder, self.report = resume[0], dict(resume[1])
        else:
            key = secrets.token_hex(8)
            clean = re.sub(r"[^\w\- ]+", "", title).strip()[:40] or "Rettung"
            self.folder = os.path.join(target.root, FOLDER, f"{clean} {time.strftime('%Y-%m-%d')} {key[:4]}")
            self.report = {"key": key, "title": title.strip()[:120], "mode": mode, "started": time.time(), "rescued_bytes": 0, "bad_bytes": 0, "progress": 0}
        self.report.update(machine=machine(), disk=disk.name[:120], disk_serial=disk.serial[:80], disk_bytes=disk.bytes,
                           health=health[0], health_detail=health[1][:500], target=target.name[:120],
                           folder=os.path.relpath(self.folder, target.root)[:200], state="running", message="", synced=False)

    # state
    def save(self):
        try: write_json(os.path.join(self.folder, REPORT), self.report)
        except OSError: pass
        self.changed(self)
    def finish(self, state, message):
        self.report.update(state=state, message=message[:1000])
        self.save()
    @property
    def active(self): return self.report["state"] == "running"
    def start(self): threading.Thread(target=self._run, daemon=True).start()
    def stop(self):
        self.stopping = True
        p = self.process
        if p and p.poll() is None: p.send_signal(signal.SIGINT)

    def _run(self):
        try:
            os.makedirs(self.folder, exist_ok=True)
            self.save()
            self.protect()
            (self._image if self.mode == "image" else self._files)()
        except Exception as e:                                   # every failure must reach the screen and the report
            self.finish("failed", str(e) or type(e).__name__)

    def protect(self):
        """Read-only for the kernel: from here on no program can write to the source disk."""
        for p in self.disk.parts:
            for m in p.mounts: run("umount", m)
        for path in [self.disk.path] + [p.path for p in self.disk.parts]:
            code, _, err = run("blockdev", "--setro", path)
            if code != 0: raise RuntimeError(f"Der Schreibschutz für {path} ließ sich nicht einschalten. Es wurde nichts gelesen oder verändert.\n{err.strip()}")

    def _image(self):
        image, mapfile = os.path.join(self.folder, IMAGE), os.path.join(self.folder, MAP)
        have = os.path.getsize(image) if os.path.exists(image) else 0
        need = self.disk.bytes - have + 200_000_000
        if self.target.free < need:
            raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden {size(need)}.")
        common = ["ddrescue", "--mapfile-interval=3,30"]
        for step, options in (("Gut lesbare Bereiche werden gerettet", ["-n"]),
                              ("Schwierige Bereiche werden erneut gelesen", ["-d", "-r2", "-b", str(self.disk.sector)])):
            self.step = step
            code, error = self._watch(common + options + [self.disk.path, image, mapfile], lambda: self._read_map(mapfile))
            self._read_map(mapfile)
            if self.stopping: return self.finish("paused", "Angehalten. Kann mit derselben Zielfestplatte fortgesetzt werden.")
            if code != 0: raise RuntimeError(self._reason(error) or f"ddrescue wurde beendet (Code {code}).")
            if self.report["rescued_bytes"] >= self.disk.bytes: break
        bad = self.disk.bytes - self.report["rescued_bytes"]
        self.report.update(progress=1, bad_bytes=max(0, bad))
        if self.report["rescued_bytes"] == 0:
            return self.finish("failed", "Von dieser Festplatte ließ sich nichts lesen. Sie braucht vermutlich ein Datenrettungslabor.")
        self.finish("done", "Vollständig gerettet." if bad <= 0 else f"Gerettet bis auf {size(bad)}, die nicht lesbar waren.")

    def _reason(self, error):
        if not os.path.ismount(self.target.root) or "No space" in error or "Input/output error" in error and "utfile" in error:
            return "Die Zielfestplatte ist voll oder wurde getrennt. Bitte wieder anschließen und die Rettung fortsetzen."
        if not os.path.exists(self.disk.path): return "Die Quellfestplatte ist nicht mehr verbunden. Bitte neu anschließen und die Rettung fortsetzen."
        return error.strip()[-600:]

    def _read_map(self, mapfile):
        try:
            with open(mapfile) as f: good, bad, _ = parse_map(f.read())
        except OSError: return
        self.report.update(rescued_bytes=good, bad_bytes=bad, progress=min(0.999, round((good + bad) / max(self.disk.bytes, 1), 4)))

    def _watch(self, cmd, update):
        """Runs a program, calls `update` every 2 s and measures the speed."""
        log = os.path.join(self.folder, "protokoll.txt")
        with open(log, "ab") as err:
            begin = err.tell()
            self.process = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err, env=dict(os.environ, LC_ALL="C.UTF-8"))
            history = [(time.monotonic(), self.report["rescued_bytes"])]
            last_save = 0
            while self.process.poll() is None:
                time.sleep(2)
                if self.stopping: self.process.send_signal(signal.SIGINT)
                update()
                now = time.monotonic()
                history = [h for h in history if now - h[0] < 60] + [(now, self.report["rescued_bytes"])]
                self.speed = max(0, (history[-1][1] - history[0][1]) / max(1, history[-1][0] - history[0][0]))
                if now - last_save > 15: self.save(); last_save = now
                else: self.changed(self)
        with open(log, "rb") as f:
            f.seek(begin); return self.process.returncode, f.read().decode("utf-8", "replace")

    def _files(self):
        parts = self.disk.readable_parts
        if not parts: raise RuntimeError("Auf dieser Festplatte gibt es keinen Bereich, dessen Dateien sich hier direkt lesen lassen. Bitte „Ganze Festplatte“ wählen.")
        mounted, errors, copied_before = [], 0, 0
        try:
            for p in parts:
                root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
                for kind, options in {"ntfs": [("ntfs3", "ro"), ("ntfs-3g", "ro")], "ext3": [("ext4", "ro,noload")], "ext4": [("ext4", "ro,noload")],
                                      "xfs": [("xfs", "ro,norecovery")], "btrfs": [("btrfs", "ro,rescue=nologreplay")]}.get(p.fstype, [(p.fstype, "ro")]):
                    if run("mount", "-t", kind, "-o", options, p.path, root)[0] == 0: mounted.append((p, root)); break
            if not mounted: raise RuntimeError("Das Dateisystem ist beschädigt und lässt sich nicht öffnen. Bitte „Ganze Festplatte“ wählen.")
            used = {}
            for p, root in mounted:
                s = os.statvfs(root); used[root] = (s.f_blocks - s.f_bfree) * s.f_frsize
            total = max(1, sum(used.values()))
            if self.target.free < total: raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden bis zu {size(total)}.")
            for p, root in mounted:
                name = re.sub(r"[^\w\- ]+", "", p.label) or os.path.basename(p.path)
                self.step = f"Dateien von „{p.label or name}“ werden kopiert"
                goal = os.path.join(self.folder, "Dateien", name); os.makedirs(goal, exist_ok=True)
                start_free = self.target.free
                def update():
                    done = copied_before + max(0, start_free - self.target.free)
                    self.report.update(rescued_bytes=done, progress=min(0.99, round(done / total, 4)))
                skip = [x for s in SKIP for x in ("--exclude", s)]
                code, error = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *skip, root + "/", goal + "/"], update)
                update(); copied_before = self.report["rescued_bytes"]
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                errors += len(re.findall(r"^rsync: .*(?:failed|errors)", error, re.M))
                if code not in (0, 23, 24): raise RuntimeError(self._reason(error) or f"Kopieren abgebrochen (Code {code}).")
            missing = len(parts) - len(mounted)
            notes = ([("1 Datei ließ" if errors == 1 else f"{errors} Dateien ließen") + " sich nicht kopieren (siehe protokoll.txt)"] if errors else []) + ([f"{missing} Bereich(e) nicht lesbar"] if missing else [])
            self.report["progress"] = 1
            self.finish("done", "Dateien kopiert." if not notes else "Dateien kopiert, aber: " + ", ".join(notes) + ". Für den Rest „Ganze Festplatte“ verwenden.")
        finally:
            for _, root in mounted: run("umount", root)


# ---------------------------------------------------------------- reports to the workshop database

FIELDS = ("key", "title", "machine", "disk", "disk_serial", "disk_bytes", "health", "health_detail", "mode", "state", "progress",
          "rescued_bytes", "bad_bytes", "target", "folder", "message")


class Reporter:
    """Sends reports in the background. Without a connection they stay on the target drive and are sent later."""
    def __init__(self, access, status):
        self.access, self.status = access, status               # status(connected, text) from the reporter thread
        self.token = self.location = self.stick = None
        self.records, self.queue = {}, {}
        self.lock, self.wake = threading.Lock(), threading.Event()
        self.on_sent = lambda report: None

    @staticmethod
    def load(folder):
        try:
            with open(os.path.join(folder, "zugang.json"), encoding="utf-8") as f: a = json.load(f)
            return a if all(a.get(k) for k in ("server", "username", "password")) else None
        except (OSError, ValueError): return None

    def start(self): threading.Thread(target=self._loop, daemon=True).start()
    def push(self, report, urgent=False):
        with self.lock: self.queue[report["key"]] = dict(report)
        if urgent: self.wake.set()
    @property
    def pending(self):
        with self.lock: return bool(self.queue)

    def call(self, method, path, body=None):
        headers = {"Content-Type": "application/json", "User-Agent": "OSStudio-Rettung/1"}
        if self.token: headers["Authorization"] = self.token
        request = urllib.request.Request(self.access["server"].rstrip("/") + path, method=method, headers=headers,
                                         data=None if body is None else json.dumps(body).encode())
        with urllib.request.urlopen(request, timeout=20) as answer: return json.loads(answer.read() or b"{}")

    def login(self):
        self.token = None
        a = self.call("POST", "/api/collections/rescue_sticks/auth-with-password", {"identity": self.access["username"], "password": self.access["password"]})
        self.token, self.stick, self.location = a["token"], a["record"]["id"], a["record"]["location"]

    def send(self, report):
        body, key = {k: report[k] for k in FIELDS if k in report}, report["key"]
        if key not in self.records:
            query = urllib.parse.urlencode({"filter": f"key='{key}'", "perPage": 1})
            items = self.call("GET", "/api/collections/rescue_jobs/records?" + query)["items"]
            if items: self.records[key] = items[0]["id"]
        if key in self.records:
            body.pop("key")
            self.call("PATCH", "/api/collections/rescue_jobs/records/" + self.records[key], body)
        else:
            body.update(stick=self.stick, location=self.location)
            self.records[key] = self.call("POST", "/api/collections/rescue_jobs/records", body)["id"]

    def step(self):
        """One attempt; returns the seconds to wait before the next one."""
        try:
            if not self.token: self.login()
            with self.lock: work = list(self.queue.values())
            for report in work:
                try: self.send(report)
                except urllib.error.HTTPError as e:
                    if e.code == 401: raise
                    if e.code == 404: self.records.pop(report["key"], None)   # deleted in OS Studio meanwhile
                    if e.code in (400, 404) and report.get("_tries", 0) < 2:
                        with self.lock:
                            if self.queue.get(report["key"]) == report: self.queue[report["key"]]["_tries"] = report.get("_tries", 0) + 1
                        continue
                    if e.code not in (400, 403, 404): raise
                with self.lock:
                    if self.queue.get(report["key"]) == report: del self.queue[report["key"]]
                self.on_sent(report)
            self.status(True, "Verbunden mit " + (self.access.get("location") or "der Werkstatt"))
            return 10
        except urllib.error.HTTPError as e:
            self.token = None
            if e.code in (400, 401, 403): self.status(False, "Zugang gesperrt – Stick in OS Studio neu erstellen"); return 120
            self.status(False, f"Server antwortet nicht richtig ({e.code})"); return 30
        except Exception as e:
            text = "Datum des Rechners ist falsch" if "certificate is not yet valid" in str(e) or "certificate has expired" in str(e) else "Kein Internet"
            self.status(False, text); return 15

    def _loop(self):
        while True:
            pause = self.step()
            self.wake.wait(pause); self.wake.clear()


# ---------------------------------------------------------------- Wi-Fi

def wifi_networks():
    run("nmcli", "radio", "wifi", "on")
    code, out, err = run("nmcli", "-t", "-e", "yes", "-f", "SIGNAL,SECURITY,SSID", "dev", "wifi", "list", "--rescan", "yes", timeout=40)
    if code != 0: raise RuntimeError(err.strip() or "Kein WLAN gefunden.")
    best = {}
    for line in out.splitlines():
        parts = re.split(r"(?<!\\):", line, maxsplit=2)
        if len(parts) < 3 or not parts[2]: continue
        name = re.sub(r"\\(.)", r"\1", parts[2])
        if name not in best or int(parts[0] or 0) > best[name][0]: best[name] = (int(parts[0] or 0), parts[1] not in ("", "--"))
    return [(n, s, locked) for n, (s, locked) in sorted(best.items(), key=lambda x: -x[1][0])]


def wifi_connect(name, password):
    code, out, err = run("nmcli", "dev", "wifi", "connect", name, *(["password", password] if password else []), timeout=60)
    if code != 0: raise RuntimeError("Verbindung fehlgeschlagen. Bitte das WLAN-Passwort prüfen.")


def online():
    """Kind of the active connection ("Netzwerkkabel", "WLAN …") or None."""
    code, out, _ = run("nmcli", "-t", "-e", "no", "-f", "TYPE,STATE,CONNECTION", "dev", timeout=15)
    best = None
    for line in out.splitlines() if code == 0 else ():
        kind, state, name = (line.split(":", 2) + ["", ""])[:3]
        if state != "connected": continue
        if kind == "ethernet": return "Netzwerkkabel"
        if kind == "wifi": best = f"WLAN „{name}“"
    return best


# ---------------------------------------------------------------- setup: display, keyboard, remembered settings

KEYBOARDS = [("de", "nodeadkeys", "Deutsch", "PC-Tastatur"), ("de", "mac_nodeadkeys", "Deutsch", "Apple-Tastatur"), ("ch", "de_nodeadkeys", "Schweiz", "Deutsch"),
             ("us", "", "Englisch", "USA"), ("gb", "", "Englisch", "Großbritannien"), ("fr", "nodeadkeys", "Französisch", "AZERTY"), ("tr", "", "Türkisch", "Q-Tastatur"), ("pl", "", "Polnisch", "Programmierer")]
SIZES = [(0.85, "Klein"), (1.0, "Normal"), (1.25, "Groß"), (1.6, "Sehr groß"), (2.0, "Retina / 4K")]
DEFAULTS = {"theme": "dark", "keyboard": 0, "size": None, "screens": {}}
SETTINGS = "einstellungen.json"


def parse_screens(text):
    """`xrandr --query` → [{name, modes: [(width, height)], current, best}] of the connected displays, main display first."""
    found = []
    for line in text.splitlines():
        head = re.match(r"(\S+) (connected|disconnected)( primary)?", line)
        if head: found.append({"name": head[1], "on": head[2] == "connected", "main": bool(head[3]), "modes": [], "current": None, "best": None}); continue
        mode = re.match(r"\s+(\d+)x(\d+)\s+(.*)", line)
        if not mode or not found: continue
        m = (int(mode[1]), int(mode[2])); s = found[-1]
        if m not in s["modes"]: s["modes"].append(m)
        if "*" in mode[3]: s["current"] = m
        if "+" in mode[3] and not s["best"]: s["best"] = m
    found = [s for s in found if s["on"] and s["modes"]]
    for s in found: s["modes"].sort(key=lambda m: (-m[0] * m[1], -m[0]))
    return sorted(found, key=lambda s: not s["main"])


def screens():
    code, out, _ = run("xrandr", "--query", timeout=15)
    return parse_screens(out) if code == 0 else []


def aspect(mode):
    """"16:9" and so on; panels are often a few pixels off."""
    ratio = mode[0] / mode[1]
    name, value = min((("4:3", 4 / 3), ("5:4", 1.25), ("3:2", 1.5), ("16:10", 1.6), ("16:9", 16 / 9), ("21:9", 2.37), ("32:9", 32 / 9)), key=lambda x: abs(x[1] - ratio))
    return name


def useful_modes(screen, count=6):
    """A short list to choose from: nothing too small for the program, always with the recommended and the current one.
    Same shape as the display first, and nothing larger than recommended before anything smaller."""
    keep = {m for m in (screen["best"], screen["current"]) if m}
    rest = [m for m in screen["modes"] if m not in keep and m[0] >= 1024 and m[1] >= 700]
    best = screen["best"] or screen["current"]
    if best: rest.sort(key=lambda m: (m[0] * m[1] > best[0] * best[1], aspect(m) != aspect(best), -m[0] * m[1]))
    return sorted(keep | set(rest[:max(0, count - len(keep))]), key=lambda m: (-m[0] * m[1], -m[0]))


def set_mode(name, mode):
    code, _, err = run("xrandr", "--output", name, "--mode", f"{mode[0]}x{mode[1]}", timeout=20)
    if code != 0: raise RuntimeError("Diese Auflösung kann der Bildschirm nicht anzeigen.")


def set_keyboard(index):
    layout, variant = KEYBOARDS[index][:2]
    return run("setxkbmap", "-layout", layout, "-variant", variant, timeout=15)[0] == 0


def fitting_size(height):
    return 2.0 if height >= 2000 else 1.6 if height >= 1600 else 1.25 if height >= 1300 else 0.85 if height < 780 else 1.0


def screen_key(name):
    """Remembers a resolution per computer model and connector. No serial numbers."""
    return f"{machine()} · {name}"


def load_settings(folder):
    try:
        with open(os.path.join(folder, SETTINGS), encoding="utf-8") as f: stored = json.load(f)
    except (OSError, ValueError): stored = {}
    s = {k: type(v)(v) if isinstance(v, dict) else v for k, v in DEFAULTS.items()}
    if not isinstance(stored, dict): return s
    if stored.get("theme") in ("dark", "light"): s["theme"] = stored["theme"]
    k = stored.get("keyboard")
    if type(k) is int and 0 <= k < len(KEYBOARDS): s["keyboard"] = k
    if stored.get("size") in [x for x, _ in SIZES]: s["size"] = stored["size"]
    if isinstance(stored.get("screens"), dict):
        s["screens"] = {str(a): [int(b[0]), int(b[1])] for a, b in stored["screens"].items() if isinstance(b, list) and len(b) == 2 and all(type(x) is int for x in b)}
    return s


def save_settings(folder, settings, boot=BOOT):
    """Keeps the choices for this session and, if possible, on the stick for the next start."""
    write_json(os.path.join(folder, SETTINGS), settings)
    stick = os.path.join(boot, "osstudio")
    if not os.path.isdir(stick): return False
    if run("mount", "-o", "remount,rw", boot)[0] != 0: return False
    try:
        write_json(os.path.join(stick, SETTINGS), settings); return True
    except OSError: return False
    finally: run("sync", "-f", boot); run("mount", "-o", "remount,ro", boot)
