"""OSStudio Revive – disk logic, ddrescue/rsync jobs and reports. No GUI code, so it can be tested anywhere.

Rules: a rescue switches the source disk to read-only before anything touches it and never formats anything. Only cloning, erasing
and the Windows repair write to a disk, after a separate confirmation; every such write goes through writable(). Reports contain facts about the job only, never customer files or file names."""
from __future__ import annotations
import array, base64, bisect, contextlib, ctypes, fnmatch, glob, hashlib, itertools, json, mmap, os, re, secrets, shutil, signal, struct, subprocess, tempfile, threading, time, zlib
import urllib.error, urllib.parse, urllib.request

BOOT = "/run/archiso/bootmnt"
TARGET_MOUNT = "/mnt/osstudio-ziel"
SOURCE_MOUNT = "/mnt/osstudio-quelle"
FOLDER = "OS-Studio-Rettung"
IMAGE, MAP, REPORT = "festplatte.dmg", "festplatte.map", "bericht.json"
WRITABLE = {"exfat": "exFAT"}                              # targets: the one format that Mac, Windows and this system all write
READABLE = {"ntfs", "hfsplus", "hfs", "exfat", "vfat", "ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs", "jfs", "nilfs2", "udf", "iso9660", "apfs"}
NAMES = {"apfs": "APFS", "hfsplus": "Mac OS Extended", "hfs": "Mac OS Standard", "vfat": "FAT32", "exfat": "exFAT", "ntfs": "NTFS", "btrfs": "Btrfs", "xfs": "XFS", "udf": "UDF", "iso9660": "CD/DVD",
         "f2fs": "F2FS", "jfs": "JFS", "nilfs2": "NILFS", "BitLocker": "BitLocker, verschlüsselt", "crypto_LUKS": "LUKS, verschlüsselt", "LVM2_member": "Linux LVM", "CoreStorage": "FileVault, verschlüsselt"}
SKIP = ["/pagefile.sys", "/swapfile.sys", "/hiberfil.sys", "/$Recycle.Bin", "/System Volume Information", "/private/var/vm",
        "/.Trashes", "/.Spotlight-V100", "/.fseventsd", "/.DocumentRevisions-V100", "/proc", "/sys", "/dev", "/run", "/swapfile",
        "/.HFS+ Private Directory Data*", "/*HFS+ Private Data*", "/.journal", "/.journal_info_block"]


def run(*cmd, timeout=60, data=None):
    env = dict(os.environ, LC_ALL="C.UTF-8")
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=timeout, env=env, **(dict(stdin=subprocess.DEVNULL) if data is None else dict(input=data)))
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
        self.parts = [x for p in (d.get("children") or []) if p.get("type") in ("part", "crypt", "lvm") for x in inside(p, self)]
        if d.get("fstype") and not self.parts:
            self.parts = inside(d, self)

    @property
    def kind(self):
        types = {p.fstype for p in self.parts}
        if types & {"apfs", "hfsplus", "CoreStorage"}: return "Mac"
        if types & {"ntfs", "BitLocker"}: return "Windows"
        if types & {"ext4", "btrfs", "xfs", "crypto_LUKS"}: return "Linux"
        return ""

    @property
    def readable_parts(self):
        return [p for p in self.parts if p.fstype in READABLE and (p.bytes > 600_000_000 or p.bytes > self.bytes / 2)]

    @property
    def formats(self):
        """File systems of the larger areas, for the screen."""
        found = [NAMES.get(p.fstype, p.fstype) for p in self.parts if p.fstype and (p.bytes > 600_000_000 or p.bytes > self.bytes / 2)]
        return ", ".join(dict.fromkeys(found))


class Part:
    def __init__(self, p, disk):
        self.path = p["path"]
        self.fstype = p.get("fstype") or ""
        self.label = (p.get("label") or "").strip()
        self.bytes = int(p.get("size") or 0)
        self.mounts = [m for m in (p.get("mountpoints") or []) if m]
        if not self.fstype and (p.get("parttype") or "").lower() == "53746f72-6167-11aa-aa11-00306543ecac": self.fstype = "CoreStorage"
        self.disk = disk
        self.outer = None                                       # the encrypted area this one was opened from


def inside(p, disk, outer=None):
    """A partition, or what was opened inside it with a password."""
    this = Part(p, disk); this.outer = outer
    deeper = [c for c in p.get("children") or [] if c.get("type") in ("crypt", "lvm")]
    return [x for c in deeper for x in inside(c, disk, outer or this)] or [this]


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
    code, out, err = run("lsblk", "-J", "-b", "-o", "NAME,PATH,TYPE,SIZE,MODEL,VENDOR,SERIAL,TRAN,FSTYPE,LABEL,MOUNTPOINTS,LOG-SEC,PARTTYPE")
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
            why = f"ist mit {d.formats} formatiert, als Ziel geht nur ExFAT" if d.formats else "ist nicht mit ExFAT formatiert"
            hints.append(f"{d.name} ({size(d.bytes)}) {why}. Am Mac im Festplattendienstprogramm als ExFAT formatieren, dabei wird sie gelöscht.")
    return usable, hints


class NetworkTarget:
    """A share on a NAS or server the rescued data goes to – no target disk at the broken computer. Same role as Target. The password is only held until the share is mounted, then forgotten; it never stands on a command line."""
    def __init__(self, kind, server, share, sub, user, secret):
        self.kind, self.server, self.share = kind, (server or "").strip().rstrip("/"), (share or "").strip().strip("/")
        self.sub, self.user, self.secret = (sub or "").strip().strip("/"), (user or "").strip(), secret or ""
        self.name = f"{self.server}/{self.share}" + (f"/{self.sub}" if self.sub else "")
        self.part = None; self.base = os.path.join(TARGET_MOUNT, "netz")
        self.root = os.path.join(self.base, self.sub) if self.sub else self.base
    def mount(self):
        if not self.server or not self.share: raise RuntimeError("Bitte Adresse und Freigabe des Netzlaufwerks eingeben.")
        os.makedirs(self.base, exist_ok=True)
        if not os.path.ismount(self.base): (self._mount_smb if self.kind == "smb" else self._mount_nfs)()
        self.secret = ""                                        # from here on the mount holds it, the program no longer needs it
        if self.sub:
            try: os.makedirs(self.root, exist_ok=True)
            except OSError as e: raise RuntimeError(f"Der Unterordner „{self.sub}“ ließ sich auf „{self.name}“ nicht anlegen. ({e.strerror})")
        probe = os.path.join(self.root, ".osstudio-test")
        try:
            with open(probe, "w") as f: f.write("x")
            os.remove(probe)
        except OSError as e: raise RuntimeError(f"Auf „{self.name}“ lässt sich nicht schreiben. ({e.strerror})")
    def _mount_smb(self):
        src = f"//{self.server}/{self.share}"; creds = os.path.join("/run", f"osstudio-smb-{secrets.token_hex(4)}"); err = ""
        try:
            with os.fdopen(os.open(creds, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f: f.write(f"username={self.user}\npassword={self.secret}\ndomain=\n")
            for vers in ("3.1.1", "3.0", "2.1", "1.0"):
                base = f"rw,vers={vers},iocharset=utf8,uid=0,gid=0,file_mode=0660,dir_mode=0770,nounix"
                code, _, err = run("mount", "-t", "cifs", src, self.base, "-o", base + (f",credentials={creds}" if self.user else ",guest"), timeout=40)
                if code == 0: return
            raise RuntimeError(f"„{src}“ ließ sich nicht verbinden. Bitte Adresse, Freigabe, Benutzer und Passwort prüfen.\n{err.strip()[-200:]}")
        finally:
            try: os.remove(creds)
            except OSError: pass
    def _mount_nfs(self):
        src = f"{self.server}:/{self.share}"
        code, _, err = run("mount", "-t", "nfs", src, self.base, "-o", "rw,soft,timeo=100,retrans=2", timeout=40)
        if code != 0: raise RuntimeError(f"„{src}“ ließ sich nicht verbinden. Bitte Adresse und Freigabe prüfen.\n{err.strip()[-200:]}")
    @property
    def free(self):
        try: s = os.statvfs(self.root); return s.f_bavail * s.f_frsize
        except OSError: return 0
    def unmount(self):
        run("sync", timeout=600)
        if os.path.ismount(self.base): return run("umount", self.base, timeout=120)[0] == 0 or run("umount", "-l", self.base, timeout=30)[0] == 0
        return True


def write_json(path, value):
    with open(path + ".neu", "w", encoding="utf-8") as f:
        json.dump(value, f, ensure_ascii=False, indent=1); f.flush(); os.fsync(f.fileno())
    os.replace(path + ".neu", path)


def write_sys(path, value):
    try:
        with open(path, "w") as f: f.write(value)
        return True
    except OSError: return False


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


def _look_inside(part, use):
    """Runs use(target) with the drive mounted read-only, or as it is if it is mounted already."""
    t = Target(part); own = not os.path.ismount(t.root)
    if own:
        os.makedirs(t.root, exist_ok=True)
        if run("mount", "-t", part.fstype, "-o", "ro,noatime", part.path, t.root)[0] != 0: return None
    try: return use(t)
    finally:
        if own: run("umount", t.root, timeout=600)


def earlier(all_disks):
    """Rescues that lie on the connected target drives: [{key, title, disk, state, started, bytes, target, part}], newest first."""
    def bytes_in(folder): return sum(os.lstat(os.path.join(d, f)).st_size for d, _, names in os.walk(folder) for f in names)
    def use(t): return [dict(key=r["key"], title=str(r.get("title") or ""), disk=str(r.get("disk") or ""), state=str(r.get("state") or ""), started=r.get("started") or 0, bytes=bytes_in(folder), target=t.name, part=t.part) for folder, r in saved_reports(t.root)]
    found = [x for d in all_disks for p in d.parts if p.fstype in WRITABLE for x in _look_inside(p, use) or []]
    return sorted(found, key=lambda x: -x["started"])


def delete_earlier(all_disks, target_name, keys):
    """Deletes whole rescue folders for good; returns the keys that are gone. Only drives with this name that really hold them are opened for writing."""
    gone, keys = set(), set(keys)
    for part in (p for d in all_disks for p in d.parts if p.fstype in WRITABLE and (p.label or d.name) == target_name):
        if not _look_inside(part, lambda t: any(r["key"] in keys for _, r in saved_reports(t.root))): continue
        t = Target(part); own = not os.path.ismount(t.root)
        try:
            if own and run("mount", "-t", part.fstype, "-o", "rw,noatime", part.path, t.root)[0] != 0: raise RuntimeError(f"„{t.name}“ lässt sich nicht beschreiben.")
            for folder, r in saved_reports(t.root):
                if r["key"] not in keys or os.path.islink(folder) or os.path.dirname(folder) != os.path.join(t.root, FOLDER): continue
                # The report goes last: after an interruption the rest can still be found and deleted.
                for name in os.listdir(folder):
                    path = os.path.join(folder, name)
                    if name != REPORT: shutil.rmtree(path) if os.path.isdir(path) and not os.path.islink(path) else os.remove(path)
                shutil.rmtree(folder); gone.add(r["key"])
        except OSError as e: raise RuntimeError(f"„{t.name}“: Löschen nicht möglich ({e.strerror}).")
        finally:
            if own: t.unmount()
            else: run("sync", timeout=600)
    return gone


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


# ---------------------------------------------------------------- APFS

# Linux has no driver for the Mac's file system and the Sleuth Kit gives up at empty and compressed files,
# so it is read here directly. Everything damaged is skipped and counted instead of ending the rescue.

def bits_at(data, position, count):
    return int.from_bytes(data[position >> 3:(position >> 3) + 8], "little") >> (position & 7) & ((1 << count) - 1)


def repeat(out, distance, length):
    """Appends `length` bytes that were already written `distance` bytes ago."""
    if not 0 < distance <= len(out): raise ValueError("compressed data is damaged")
    start = len(out) - distance
    if distance >= length: out += out[start:start + length]
    else: out += (out[start:] * (length // distance + 1))[:length]


def lzvn(data, limit):
    """Apple's LZVN, up to `limit` bytes."""
    out, i, end, distance = bytearray(), 0, len(data), 0
    while i < end and len(out) < limit:
        op = data[i]; high = op >> 4
        if op == 6: break                                                  # end of the stream
        if op in (0x0E, 0x16): i += 1; continue
        if high == 14: n = op & 15; i += 1; literal, length = (n, 0) if n else (data[i] + 16, 0); i += 0 if n else 1
        elif high == 15: n = op & 15; i += 1; literal, length = (0, n) if n else (0, data[i] + 16); i += 0 if n else 1
        elif high in (10, 11):
            pair = data[i + 1] | data[i + 2] << 8; literal, length, distance = op >> 3 & 3, ((op & 7) << 2 | pair & 3) + 3, pair >> 2; i += 3
        elif high in (7, 13) or op < 0x40 and op & 7 == 6: raise ValueError("compressed data is damaged")
        else:
            literal, length = op >> 6, (op >> 3 & 7) + 3
            if op & 7 == 7: distance = data[i + 1] | data[i + 2] << 8; i += 3
            elif op & 7 == 6: i += 1
            else: distance = (op & 7) << 8 | data[i + 1]; i += 2
        if literal: out += data[i:i + literal]; i += literal
        if length: repeat(out, distance, length)
    return bytes(out[:limit])


def bases(extra):
    found, base = [], 0
    for n in extra: found.append((n, base)); base += 1 << n
    return found


FSE_L, FSE_M = bases([0] * 16 + [2, 3, 5, 8]), bases([0] * 16 + [3, 5, 8, 11])
FSE_D = bases([n for n in range(16) for _ in range(4)])
FREQ_BITS = (2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14) * 2
FREQ_VALUE = (0, 2, 1, 4, 0, 3, 1, -1, 0, 2, 1, 5, 0, 3, 1, -1, 0, 2, 1, 6, 0, 3, 1, -1, 0, 2, 1, 7, 0, 3, 1, -1)


def fse_table(frequencies, states, values):
    """[(bits, next state, extra bits, value)] for every state of the entropy coder."""
    table = []
    for symbol, f in enumerate(frequencies):
        if not f: continue
        k = states.bit_length() - f.bit_length(); first = (2 * states >> k) - f; extra, value = values[symbol]
        for j in range(f): table.append((k, ((f + j) << k) - states, extra, value) if j < first else (k - 1, (j - first) << (k - 1), extra, value))
    if len(table) > states: raise ValueError("compressed data is damaged")
    return table + [(0, 0, 0, 0)] * (states - len(table))


def lzfse(data, limit):
    """Apple's LZFSE, up to `limit` bytes."""
    out, i = bytearray(), 0
    plain = [(0, n) for n in range(256)]
    while len(out) < limit:
        magic, size_ = data[i:i + 4], int.from_bytes(data[i + 4:i + 8], "little")
        if magic == b"bvx$": break
        if magic == b"bvx-": out += data[i + 8:i + 8 + size_]; i += 8 + size_; continue
        if magic == b"bvxn":
            length = int.from_bytes(data[i + 8:i + 12], "little"); out += lzvn(data[i + 12:i + 12 + length], size_); i += 12 + length; continue
        if magic != b"bvx2": raise ValueError("compressed data is damaged")
        a, b, c = struct.unpack_from("<3Q", data, i + 8)
        field = lambda v, at, n: v >> at & ((1 << n) - 1)
        literals, literal_bytes, matches, literal_bits = field(a, 0, 20), field(a, 20, 20), field(a, 40, 20), field(a, 60, 3) - 7
        states, lmd_bytes, lmd_bits = [field(b, n, 10) for n in (0, 10, 20, 30)], field(b, 40, 20), field(b, 60, 3) - 7
        header, sl, sm, sd = field(c, 0, 32), field(c, 32, 10), field(c, 42, 10), field(c, 52, 10)
        freq, position = [], 0; packed = data[i + 32:i + header] + bytes(8)
        for _ in range(360 if header > 32 else 0):
            v = bits_at(packed, position, 14); n = FREQ_BITS[v & 31]; position += n
            freq.append(FREQ_VALUE[v & 31] if n < 8 else 8 + (v >> 4 & 15) if n == 8 else 24 + (v >> 4 & 0x3ff))
        freq = freq or [0] * 360
        tl, tm, td, tx = fse_table(freq[:20], 64, FSE_L), fse_table(freq[20:40], 64, FSE_M), fse_table(freq[40:104], 256, FSE_D), fse_table(freq[104:], 1024, plain)
        i += header; stream = data[i:i + literal_bytes]; i += literal_bytes; p = 8 * len(stream) + literal_bits; text = bytearray(); number = int.from_bytes
        s0, s1, s2, s3 = states
        for _ in range((literals + 3) // 4):                               # four coders take turns
            k0, n0, _, v0 = tx[s0]; k1, n1, _, v1 = tx[s1]; k2, n2, _, v2 = tx[s2]; k3, n3, _, v3 = tx[s3]
            p -= k0 + k1 + k2 + k3
            if p < 0: raise ValueError("compressed data is damaged")
            w = number(stream[p >> 3:(p >> 3) + 6], "little") >> (p & 7)
            s3 = n3 + (w & (1 << k3) - 1); w >>= k3; s2 = n2 + (w & (1 << k2) - 1); w >>= k2; s1 = n1 + (w & (1 << k1) - 1); w >>= k1; s0 = n0 + (w & (1 << k0) - 1)
            text += bytes((v0, v1, v2, v3))
        stream = data[i:i + lmd_bytes]; i += lmd_bytes; p = 8 * len(stream) + lmd_bits; at, distance = 0, 0
        for _ in range(matches):
            k, n, x, v = tl[sl]; p -= k + x; w = bits_at(stream, max(p, 0), k + x); sl = n + (w >> x); length = v + (w & (1 << x) - 1)
            k, n, x, v = tm[sm]; p -= k + x; w = bits_at(stream, max(p, 0), k + x); sm = n + (w >> x); match = v + (w & (1 << x) - 1)
            k, n, x, v = td[sd]; p -= k + x; w = bits_at(stream, max(p, 0), k + x); sd = n + (w >> x); distance = v + (w & (1 << x) - 1) or distance
            if p < 0: raise ValueError("compressed data is damaged")
            if length: out += text[at:at + length]; at += length
            if match: repeat(out, distance, match)
    return bytes(out[:limit])


def unpack_chunk(kind, data, limit):
    """One piece of a compressed file. `kind`: number from com.apple.decmpfs, 3/4 zlib, 7/8 LZVN, 9/10 as it is, 11/12 LZFSE."""
    if kind in (3, 4): return data[1:limit + 1] if data[:1] and data[0] & 15 == 15 else zlib.decompressobj().decompress(data, limit)
    if kind in (7, 8): return data[1:limit + 1] if data[:1] == b"\x06" else lzvn(data, limit)
    if kind in (11, 12): return data[1:limit + 1] if data[:1] == b"\xff" else lzfse(data, limit)
    if kind in (9, 10): return data[1:limit + 1]
    raise ValueError(f"unknown compression {kind}")


KEYS, SECRETS = {}, []                                                 # opened volumes and what opened them; in memory only, until the rescue ends


def aes(key, data, encrypt=False):
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    c = Cipher(algorithms.AES(key), modes.ECB()); c = c.encryptor() if encrypt else c.decryptor()
    return c.update(data) + c.finalize()


def xts(key, sector, data):
    """Decrypts AES-XTS with sectors of 512 bytes. All sectors at once, because one call per sector would be many times slower."""
    half, n = len(key) // 2, len(data) // 512; lanes = int.from_bytes((b"\1" + bytes(15)) * n, "little"); top = lanes << 127
    t = int.from_bytes(aes(key[half:], b"".join((sector + i).to_bytes(16, "little") for i in range(n)), True), "little"); mask = array.array("Q", bytes(n * 512))
    for j in range(32):
        words = array.array("Q", t.to_bytes(n * 16, "little")); mask[2 * j::64] = words[0::2]; mask[2 * j + 1::64] = words[1::2]
        t = (t & ~top) << 1 ^ (t >> 127 & lanes) * 0x87
    mask = int.from_bytes(mask.tobytes(), "little"); inner = (int.from_bytes(data, "little") ^ mask).to_bytes(n * 512, "little")
    return (int.from_bytes(aes(key[:half], inner), "little") ^ mask).to_bytes(n * 512, "little")


def unwrap(key, data):
    """AES key unwrap (RFC 3394); None if the key is wrong."""
    a, r = data[:8], [data[i:i + 8] for i in range(8, len(data), 8)]; n = len(r)
    for t in range(6 * n, 0, -1):
        i = (t - 1) % n; b = aes(key, (int.from_bytes(a, "big") ^ t).to_bytes(8, "big") + r[i]); a, r[i] = b[:8], b[8:]
    return b"".join(r) if a == b"\xA6" * 8 else None


def tlv(data):
    """{tag: content} of one level of a DER structure."""
    found, at = {}, 0
    while at + 2 <= len(data):
        tag, length = data[at], data[at + 1]; at += 2
        if not tag: break
        if length & 128: n = length & 127; length = int.from_bytes(data[at:at + n], "big"); at += n
        found[tag] = data[at:at + length]; at += length
    return found


class Gone(Exception): pass                                            # the file's content was never on this disk (iCloud)


class Apfs:
    """Read-only view of an APFS container."""
    INODE, XATTR, EXTENT, NAME = 3, 4, 8, 9
    ROLES = {0: "", 1: "System", 2: "User", 4: "Recovery", 8: "VM", 0x10: "Preboot", 0x20: "Installer", 0x40: "Data", 0x80: "Baseband", 0xC0: "Update", 0x100: "xART", 0x140: "Hardware", 0x180: "Backup", 0x2C0: "Prelogin"}

    def __init__(self, path):
        self.fd = os.open(path, os.O_RDONLY); self.block = 4096; self.broken = 0; self.nodes = {}; self.volumes = []; self.volume = None; self.uuid, self.locker = b"", (0, 0)
        try: self._open()
        except BaseException: self.close(); raise
    def close(self): os.close(self.fd)
    def __enter__(self): return self
    def __exit__(self, *_): self.close()

    def raw(self, number, count=1):
        data = os.pread(self.fd, self.block * count, number * self.block)
        if len(data) != self.block * count: raise OSError(5, "short read")
        return data

    def object(self, number, key=None, count=1):
        """A block of the file system itself; its checksum must be right."""
        for attempt in (0, 1):
            try: data = self.raw(number, count); break
            except OSError:
                if attempt: raise ValueError("unreadable")
        if key: data = xts(key, number * (self.block // 512), data)
        total = second = 0; words = struct.unpack(f"<{len(data) // 4 - 2}I", data[8:]); m = 0xFFFFFFFF
        total = sum(words) % m; second = sum(itertools.accumulate(words)) % m
        low = m - (total + second) % m; high = m - (total + low) % m
        if struct.unpack_from("<Q", data)[0] != high << 32 | low: raise ValueError("checksum")
        return data

    def _open(self):
        head = os.pread(self.fd, 4096, 0)
        if head[32:36] == b"NXSB": self.block = struct.unpack_from("<I", head, 36)[0]
        if self.block not in (4096, 8192, 16384, 32768, 65536): raise ValueError("no APFS")
        points = []; base, length = 1, 256                             # where the latest states lie, if block 0 is damaged
        if head[32:36] == b"NXSB":
            count, start = struct.unpack_from("<I", head, 104)[0], struct.unpack_from("<Q", head, 112)[0]
            if not count >> 31 and count < 100_000: base, length = start, count
        for number in [*range(base, base + length), 0]:
            try: data = self.object(number)
            except (ValueError, OSError): continue
            if data[32:36] == b"NXSB": points.append((struct.unpack_from("<Q", data, 16)[0], data))
        best = []
        for _, data in sorted(points, key=lambda x: -x[0])[:8]:        # newest state first, an older one only if volumes are missing
            wanted = [n for n in struct.unpack_from("<100Q", data, 184) if n]
            try: places = self._map(struct.unpack_from("<Q", data, 160)[0])
            except ValueError: continue
            found = []
            for n in wanted:
                try: found.append(self._volume(places[n]))
                except (ValueError, KeyError): pass
            if len(found) > len(best): best = found; self.uuid = data[72:88]; self.locker = struct.unpack_from("<QQ", data, 1296)
            if len(found) == len(wanted): break
        self.volumes = best

    def _volume(self, number):
        d = self.object(number)
        if d[32:36] != b"APSB": raise ValueError("no volume")
        role = struct.unpack_from("<H", d, 964)[0]; features = struct.unpack_from("<Q", d, 56)[0]
        encrypted = not struct.unpack_from("<Q", d, 264)[0] & 1; uuid = d[240:256]
        return dict(name=d[704:960].split(b"\0")[0].decode("utf-8", "replace") or "Mac", role=self.ROLES.get(role, "Other"), encrypted=encrypted, uuid=uuid, locked=encrypted and uuid not in KEYS, omap=struct.unpack_from("<Q", d, 128)[0],
                    root=struct.unpack_from("<Q", d, 136)[0], hashed=bool(features & 9), sealed=bool(features & 0x20))

    def _entries(self, data):
        """(level, [(key, value)]) of a B-tree node."""
        flags, level, count, toc, toc_length = struct.unpack_from("<HHIHH", data, 32); start = 56 + toc; keys = start + toc_length; end = self.block - (40 if flags & 1 else 0)
        found = []
        if start + count * (4 if flags & 4 else 8) > self.block: raise ValueError("node")
        for i in range(count):
            if flags & 4: k, v = struct.unpack_from("<HH", data, start + 4 * i); found.append((data[keys + k:keys + k + 16], data[end - v:end - v + 16] if v != 0xFFFF else b""))
            else: k, kl, v, vl = struct.unpack_from("<4H", data, start + 8 * i); found.append((data[keys + k:keys + k + kl], data[end - v:end - v + vl]))
        return level, found

    def _keybag(self, place, count, uuid):
        """[(uuid, tag, data)] of a key store. It is only hidden with the public identifier of its container or volume."""
        if not place or not 0 < count < 64: raise ValueError("no keys")
        data = self.object(place, uuid + uuid, count); found, at = [], 48
        for _ in range(struct.unpack_from("<H", data, 34)[0]):
            tag, length = struct.unpack_from("<HH", data, at + 16); found.append((data[at:at + 16], tag, data[at + 24:at + 24 + length])); at += 24 + length + 15 & ~15
        return found

    def unlock(self, secret):
        """Tries a password or recovery key on every encrypted volume; the keys stay in memory only. Returns the names of the opened volumes."""
        opened = []
        if not any(v["locked"] for v in self.volumes): return opened
        keys = self._keybag(*self.locker, self.uuid)
        for v in self.volumes:
            if not v["locked"]: continue
            wrapped = [d for u, tag, d in keys if u == v["uuid"] and tag == 2]; places = [struct.unpack_from("<QQ", d) for u, tag, d in keys if u == v["uuid"] and tag == 3]
            if not wrapped or not places: continue
            volume_key = tlv(tlv(tlv(wrapped[0])[0x30])[0xA3])
            for _, tag, data in self._keybag(*places[0], v["uuid"]):
                if tag != 3: continue
                try:
                    k = tlv(tlv(tlv(data)[0x30])[0xA3]); short = k[0x82][:1] == b"\x02"
                    own = unwrap(hashlib.pbkdf2_hmac("sha256", secret.encode(), k[0x85], int.from_bytes(k[0x84], "big"), 16 if short else 32), k[0x83][:24 if short else 40])
                    if own is None: continue
                    # Volumes that came from the older FileVault 2 keep their 128-bit key; the second half is derived from it.
                    short = volume_key[0x82][:1] == b"\x02"; key = unwrap(own[:16] if short else own, volume_key[0x83][:24 if short else 40])
                except (KeyError, ValueError, IndexError): continue
                if key is None: continue
                KEYS[v["uuid"]] = key + hashlib.sha256(key + volume_key[0x81]).digest()[:16] if short else key
                v["locked"] = False; opened.append(v["name"]); break
        return opened

    def _map(self, number, coded=None):
        """Object map: {object: block}, only the newest version of each. Encrypted objects are added to `coded`."""
        newest, todo = {}, [struct.unpack_from("<Q", self.object(number), 48)[0]]; seen = set()
        while todo:
            n = todo.pop()
            if n in seen: continue
            seen.add(n)
            try: level, entries = self._entries(self.object(n))
            except (ValueError, struct.error):
                if len(seen) == 1: raise ValueError("object map")
                self.broken += 1; continue
            for key, value in entries:
                if level: todo.append(struct.unpack_from("<Q", value)[0]); continue
                oid, xid = struct.unpack_from("<QQ", key); flags, _, place = struct.unpack_from("<IIQ", value)
                if oid not in newest or newest[oid][0] < xid: newest[oid] = (xid, None if flags & 1 else place, flags)
        if coded is not None: coded.update(k for k, v in newest.items() if v[2] & 4)
        return {k: v[1] for k, v in newest.items() if v[1] is not None}

    def open(self, volume):
        self.volume = volume; self.nodes = {}; self.broken = 0; self.coded = set(); self.places = self._map(volume["omap"], self.coded); self.key = KEYS.get(volume["uuid"]) if volume["encrypted"] else None

    def _node(self, oid):
        """(level, [(object, type)], entries) of a node of the file tree, the last ones are kept."""
        node = self.nodes.get(oid)
        if node is None:
            place = oid if self.volume["sealed"] else self.places.get(oid)
            if place is None: raise ValueError("missing node")
            try: level, entries = self._entries(self.object(place, self.key if oid in self.coded else None))
            except struct.error: raise ValueError("node")
            heads = [struct.unpack_from("<Q", k)[0] if len(k) >= 8 else 0 for k, _ in entries]
            node = (level, [(h & (1 << 60) - 1, h >> 60) for h in heads], entries)
            if len(self.nodes) > 600:
                for old in list(self.nodes)[:200]: del self.nodes[old]
            self.nodes[oid] = node
        return node

    def records(self, wanted=None, oid=None, depth=0):
        """All records in order, or only those of `wanted` = (object, type)."""
        level, heads, entries = self._node(self.volume["root"] if oid is None else oid)
        first, last = (0, len(heads)) if wanted is None else (bisect.bisect_left(heads, wanted), bisect.bisect_right(heads, wanted))
        if not level:
            for i in range(first, last): yield heads[i], entries[i]
            return
        if depth > 12: raise ValueError("tree")
        for i in range(max(0, first - 1) if wanted else 0, last):
            try: child = struct.unpack_from("<Q", entries[i][1])[0]; yield from self.records(wanted, child, depth + 1)
            except (ValueError, struct.error):
                if wanted: raise ValueError("damaged")
                self.broken += 1

    def folders(self, path):
        """Names of the folders in the folder `path` of the opened volume."""
        here = 2
        for part in [x for x in path.split("/") if x] + [None]:
            inside = {}
            for _, (key, value) in self.records((here, self.NAME)):
                name = key[12:12 + (struct.unpack_from("<I", key, 8)[0] & 1023)] if self.volume["hashed"] else key[10:10 + struct.unpack_from("<H", key, 8)[0]]
                if struct.unpack_from("<H", value, 16)[0] & 15 == 4: inside[name.split(b"\0")[0].decode("utf-8", "replace")] = struct.unpack_from("<Q", value)[0]
            if part is None: return list(inside)
            if part not in inside: return []
            here = inside[part]

    def files(self, stop=lambda: False):
        """[(path, inode, data stream, size, changed, flags)] of the opened volume, in the order of the data streams."""
        folders, names, inodes = {}, [], {}
        for n, ((oid, kind), (key, value)) in enumerate(self.records()):
            if n % 5000 == 0 and stop(): return []
            try:
                if kind == self.NAME:
                    if self.volume["hashed"]: length = struct.unpack_from("<I", key, 8)[0] & 1023; name = key[12:12 + length]
                    else: length = struct.unpack_from("<H", key, 8)[0]; name = key[10:10 + length]
                    target, _, what = struct.unpack_from("<QQH", value); name = name.split(b"\0")[0].decode("utf-8", "replace")
                    if what & 15 == 4: folders[target] = (oid, name)
                    elif what & 15 == 8: names.append((target, oid, name))
                elif kind == self.INODE:
                    if struct.unpack_from("<H", value, 80)[0] & 0xF000 != 0x8000: continue
                    stream, changed = struct.unpack_from("<Q", value, 8)[0], struct.unpack_from("<Q", value, 24)[0] // 10**9; flags = struct.unpack_from("<I", value, 68)[0]
                    length = struct.unpack_from("<Q", value, 84)[0] if struct.unpack_from("<Q", value, 48)[0] & 0x40000 else 0
                    if len(value) > 96 and not flags & 0x20:
                        count = struct.unpack_from("<H", value, 92)[0]; at = 96 + 4 * count
                        for i in range(count):
                            what, _, size_ = struct.unpack_from("<BBH", value, 96 + 4 * i)
                            if what == 8: length = struct.unpack_from("<Q", value, at)[0]
                            at += size_ + 7 & ~7
                    inodes[oid] = (stream, length, changed, flags)
            except struct.error: self.broken += 1
        known, found = {2: ""}, []
        def place(folder):
            chain = []
            while folder not in known:
                if folder in chain or folder not in folders: known[folder] = None if folder == 1 else f"Ordner unbekannt/{folder}/"; break
                chain.append(folder); folder = folders[folder][0]
            for f in reversed(chain):
                if f in known: continue
                above = known[folders[f][0]]; known[f] = None if above is None else above + folders[f][1] + "/"
            return known[chain[0] if chain else folder]
        for target, folder, name in names:
            path = place(folder)
            if path is None: continue
            if target in inodes: found.append((path + name, target, *inodes[target]))
            else: self.broken += 1
        # Compressed files are programs most of the time and slow to unpack, so they come last.
        return sorted(found, key=lambda f: (bool(f[5] & 0x20), f[2]))

    def stream(self, number, length, write, errors):
        """Calls write(position, data) for all of a data stream; unreadable blocks go to `errors`."""
        for _, (key, value) in self.records((number, self.EXTENT)):
            at = struct.unpack_from("<Q", key, 8)[0]; size_, start, tweak = struct.unpack_from("<QQQ", value); size_ = min(size_ & (1 << 56) - 1, max(0, length - at))
            if not start: continue                                         # a hole
            def read(done, want):
                """Encrypted data can only be opened in whole sectors."""
                full = want + 511 & ~511 if self.key else want; data = os.pread(self.fd, full, start * self.block + done)
                if len(data) != full: raise OSError(5, "short read")
                return xts(self.key, tweak * (self.block // 512) + done // 512, data)[:want] if self.key else data
            for done in range(0, size_, 1 << 20):
                want = min(1 << 20, size_ - done)
                try: data = read(done, want)
                except OSError as e:
                    if e.filename or e.errno not in (5, 61, 84): raise
                    for piece in range(done, done + want, self.block):     # only the bad blocks are lost
                        n = min(self.block, done + want - piece)
                        try: data = read(piece, n)
                        except OSError: errors.append(at + piece); continue
                        write(at + piece, data)
                else: write(at + done, data)

    def attribute(self, inode, wanted):
        for _, (key, value) in self.records((inode, self.XATTR)):
            length = struct.unpack_from("<H", key, 8)[0]
            if key[10:10 + length].split(b"\0")[0] != wanted: continue
            flags, size_ = struct.unpack_from("<HH", value)
            if flags & 2: return value[4:4 + size_]
            number, size_ = struct.unpack_from("<QQ", value, 4); errors = []
            if size_ > 1 << 31: raise ValueError("attribute")
            data = bytearray(size_)
            def put(at, piece): data[at:at + len(piece)] = piece
            self.stream(number, size_, put, errors)
            if errors: raise ValueError("unreadable")
            return bytes(data)
        return None

    def copy(self, file, out, stop=lambda: False):
        """Writes one file into the open file `out`. Returns True if every byte could be read."""
        _, inode, number, length, _, flags = file
        def put(at, data):
            if stop(): raise InterruptedError
            out.seek(at); out.write(data)
        if flags & 0x40000000: raise Gone
        head = self.attribute(inode, b"com.apple.decmpfs") if flags & 0x20 else None
        if head is None:
            errors = []; self.stream(number, length, put, errors); out.truncate(length); return not errors
        if len(head) < 16 or head[:4] != b"fpmc": raise ValueError("compression")
        kind, length = struct.unpack_from("<IQ", head, 4)
        if kind in (1, 3, 7, 9, 11):
            data = head[16:16 + length] if kind == 1 else unpack_chunk(kind, head[16:], length) if length else b""
            put(0, data); return len(data) == length
        if kind not in (4, 8, 10, 12): raise Gone if kind == 5 or kind >> 31 else ValueError("compression")
        fork = self.attribute(inode, b"com.apple.ResourceFork") if length else b""
        if fork is None: raise ValueError("compression")
        count = (length + 0xFFFF) >> 16
        if kind == 4:
            base = struct.unpack_from(">I", fork)[0] + 4 if length else 0
            pieces = [struct.unpack_from("<II", fork, base + 4 + 8 * i) for i in range(count)]; pieces = [(base + a, base + a + n) for a, n in pieces]
        else: marks = struct.unpack_from(f"<{count + 1}I", fork) if count else (); pieces = list(zip(marks, marks[1:]))
        for i, (a, b) in enumerate(pieces):
            want = min(0x10000, length - (i << 16)); data = unpack_chunk(kind, fork[a:b], want)
            if len(data) != want: raise ValueError("compression")
            put(i << 16, data)
        out.truncate(length); return True


def pool(path):
    """Volumes of an APFS container: [(name, role, encrypted)]; empty if it cannot be read."""
    try:
        with Apfs(path) as a: return [(v["name"], v["role"], v["encrypted"]) for v in a.volumes]
    except (ValueError, OSError, struct.error): return []


def user_volumes(volumes):
    """Without the volumes that only hold macOS itself."""
    rest = [v for v in volumes if v["role"] in ("", "User", "Data", "Other") and v["name"] not in ("Preboot", "Recovery", "VM", "Update")]
    return rest or [v for v in volumes if v["role"] == "System"]


def safe_name(path):
    """A path every target format accepts."""
    return "/".join(re.sub(r'[\x00-\x1f<>:"\\|?*]', "_", x).rstrip(". ") or "_" for x in path.split("/") if x not in ("", ".", ".."))


# ---------------------------------------------------------------- job

# Ways to read a failing disk, gentle ones first. From HARD on they are repeated as long as a round still rescues something.
WAYS = [("Gut lesbare Bereiche werden zuerst gerettet", ["-n"], None),
        ("Schwierige Bereiche werden genauer gelesen", ["-d", "-r1"], None),
        ("Neuer Versuch in umgekehrter Richtung", ["-d", "-R", "-M", "-r1"], None),
        ("Neuer Versuch in winzigen Schritten und mit mehr Zeit", ["-d", "-c1", "-M", "-r2"], "patient"),
        ("Festplatte wird neu gestartet und noch einmal gelesen", ["-d", "-A", "-M", "-r1"], "restart"),
        ("Neuer Versuch mit anderem Lesemodus", ["-R", "-M", "-r1"], None)]
HARD = 2
CLOSED = {"BitLocker", "crypto_LUKS", "LVM2_member", "CoreStorage"}      # only a password opens these
LOCKS = {"BitLocker": "bitlk", "crypto_LUKS": "luks", "CoreStorage": "fvault2"}      # and this is how cryptsetup calls them
OPEN = "osstudio-"


def protect(disk):
    """Read-only for the kernel: from here on no program can write to this disk."""
    for p in disk.parts:
        for m in p.mounts: run("umount", m)
    for path in dict.fromkeys([disk.path] + [p.outer.path for p in disk.parts if p.outer] + [p.path for p in disk.parts]):
        code, _, err = run("blockdev", "--setro", path)
        if code != 0: raise RuntimeError(f"Der Schreibschutz für {path} ließ sich nicht einschalten. Es wurde nichts gelesen oder verändert.\n{err.strip()}")


def locked(disk):
    """Areas of a disk that need a password: names for the screen."""
    found = [NAMES[p.fstype].split(",")[0] for p in disk.parts if p.fstype in LOCKS]
    for p in disk.parts:
        if p.fstype != "apfs": continue
        try:
            with Apfs(p.path) as box: found += ["FileVault" for v in user_volumes(box.volumes) if v["locked"]]
        except (ValueError, OSError, struct.error): pass
    return list(dict.fromkeys(found))


def tidy(secret):
    """Recovery keys work however they were typed: BitLocker 48 digits in groups of six, FileVault capital letters."""
    digits = re.sub(r"[\s-]", "", secret)
    if re.fullmatch(r"[0-9]{48}", digits): return "-".join(digits[i:i + 6] for i in range(0, 48, 6))
    if re.fullmatch(r"[A-Za-z0-9]{4}(-[A-Za-z0-9]{4}){5}", secret.strip()): return secret.strip().upper()
    return secret


def _open_lock(kind, path, name, secret, write=False):
    code, _, err = run("cryptsetup", "open", *([] if write else ["--readonly"]), "--type", LOCKS[kind], "--key-file", "-", path, name, timeout=180, data=secret)
    if code == 0: run("udevadm", "settle", timeout=20)
    return code, err.strip()


def unlock(disk, secret):
    """Opens the encrypted areas of a disk, for reading only. The password stays in memory and is forgotten when the rescue ends."""
    protect(disk); secret = tidy(secret); opened, reason = 0, ""
    for p in disk.parts:
        if p.fstype in LOCKS:
            code, err = _open_lock(p.fstype, p.path, OPEN + os.path.basename(p.path), secret)
            if code == 0: opened += 1
            elif code != 2: reason = err.splitlines()[-1] if err else ""
        elif p.fstype == "apfs":
            try:
                with Apfs(p.path) as box: opened += len(box.unlock(secret))
            except (ValueError, OSError, struct.error): reason = "Die Schlüssel auf der Festplatte sind nicht lesbar."
    if not opened: raise RuntimeError("Dieser Bereich lässt sich nicht öffnen. " + reason if reason else "Das Passwort oder der Wiederherstellungsschlüssel stimmt nicht.")
    if secret not in SECRETS: SECRETS.append(secret)
    return opened


def close_locks(disk):
    """Closes what was opened with a password, so nothing holds on to the disk any more."""
    for p in disk.parts:
        if p.outer and os.path.basename(p.path).startswith(OPEN): run("cryptsetup", "close", os.path.basename(p.path), timeout=60)
    disk.parts = list({(p.outer or p).path: p.outer or p for p in disk.parts}.values())


def forget():
    KEYS.clear(); SECRETS.clear()


# ---------------------------------------------------------------- choosing folders

SEARCH = {"photos": ("Fotos und Videos", ["jpg", "png", "gif", "tif", "raf", "rw2", "orf", "mov", "riff", "mkv", "mpg"]), "all": ("Alle Dateien", [])}
GROUPS = [("desktop", "Schreibtisch", ("Desktop", "Schreibtisch")), ("documents", "Dokumente", ("Documents", "Dokumente", "My Documents", "Eigene Dateien")),
          ("pictures", "Bilder", ("Pictures", "Bilder", "My Documents/My Pictures", "Eigene Dateien/Eigene Bilder", "DCIM")), ("movies", "Filme", ("Movies", "Videos", "Filme")),
          ("music", "Musik", ("Music", "Musik", "My Documents/My Music", "Eigene Dateien/Eigene Musik")), ("downloads", "Downloads", ("Downloads",)),
          ("mail", "E-Mails", ("Library/Mail", "Library/Thunderbird", "AppData/Local/Microsoft/Outlook", "AppData/Roaming/Microsoft/Outlook", "AppData/Roaming/Thunderbird", ".thunderbird"))]
HOMES = [""] + [h + e for h in ("Users/*/", "home/*/", "Documents and Settings/*/", "Dokumente und Einstellungen/*/") for e in ("", "OneDrive*/", "Library/Mobile Documents/com~apple~CloudDocs/")]


def group_folders(folders, groups, homes=HOMES):
    """Folders of the chosen groups on one volume, for every user. folders(path) gives the names inside a folder."""
    known, found = {}, []
    def inside_(path):
        if path not in known: known[path] = folders(path)
        return known[path]
    def follow(path, rest):
        if not rest: found.append(path); return
        for name in inside_(path):
            if fnmatch.fnmatchcase(name.casefold(), rest[0].casefold()): follow(f"{path}/{name}" if path else name, rest[1:])
    for key, _, names in GROUPS:
        if key in groups:
            for home in homes:
                for name in names: follow("", (home + name).split("/"))
    return whole(found)


def whole(paths):
    """Without folders that lie inside another chosen one."""
    kept = []
    for p in sorted(set(paths)):
        if not any(p == k or not k or p.startswith(k + "/") for k in kept): kept.append(p)
    return kept


def folders_in(root):
    """folders(path) for a mounted file system; links are left out, they lead somewhere else."""
    def names(path):
        try:
            with os.scandir(os.path.join(root, path)) as found: return [x.name for x in found if x.is_dir(follow_symlinks=False)]
        except OSError: return []
    return names


def mount_source(kind, path, root):
    for fs, options in {"ntfs": [("ntfs3", "ro"), ("ntfs-3g", "ro"), ("ntfs3", "ro,force")], "ext3": [("ext4", "ro,noload")], "ext4": [("ext4", "ro,noload")], "hfsplus": [("hfsplus", "ro"), ("hfsplus", "ro,force")],
                        "xfs": [("xfs", "ro,norecovery")], "btrfs": [("btrfs", "ro,rescue=nologreplay"), ("btrfs", "ro,rescue=all")]}.get(kind, [(kind, "ro")]):
        if run("mount", "-t", fs, "-o", options, path, root)[0] == 0: return True
    return False


class Folders:
    """The folders of a disk, to choose from. Reads only; must be closed before the rescue starts."""
    def __init__(self, disk):
        self.lock, self.boxes, self.mounted, self.places = threading.Lock(), [], [], {}       # places: {volume: (name, folders)}
        protect(disk)
        for p in disk.readable_parts:
            if p.fstype == "apfs":
                try: box = Apfs(p.path)
                except (ValueError, OSError, struct.error): continue
                self.boxes.append(box)
                for v in user_volumes(box.volumes):
                    if not v["locked"]: self.places[f"{p.path}:{v['name']}"] = (v["name"], apfs_folders(box, v))
            else:
                root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
                if mount_source(p.fstype, p.path, root): self.mounted.append(root); self.places[p.path] = (p.label or os.path.basename(p.path), folders_in(root))
    def names(self, volume, path):
        with self.lock: return sorted((x for x in self.places[volume][1](path) if not x.startswith((".", "$")) and x != "System Volume Information"), key=str.casefold)
    def groups(self):
        """{group: number of its folders}, only those that exist."""
        with self.lock: counts = {key: sum(len(group_folders(f, {key})) for _, f in self.places.values()) for key, _, _ in GROUPS}
        return {k: n for k, n in counts.items() if n}
    def close(self):
        with self.lock:
            for box in self.boxes: box.close()
            for root in self.mounted: run("umount", root)
            self.boxes, self.mounted, self.places = [], [], {}


def apfs_folders(box, volume):
    def names(path):
        try:
            if box.volume is not volume: box.open(volume)
            return box.folders(path)
        except (ValueError, struct.error, OSError): return []
    return names


def picked(pick, volume, folders):
    """Chosen folders of one volume; None means everything."""
    if not pick: return None
    return whole([p for v, p in pick.get("paths") or [] if v == volume] + group_folders(folders, set(pick.get("groups") or [])))


class Job:
    """One rescue. Runs in its own thread; `changed(job)` is called from there on every update."""
    def __init__(self, disk, target, mode, title, changed, health=("unknown", ""), resume=None, pick=None, search=None):
        self.disk, self.target, self.mode, self.changed = disk, target, mode, changed
        self.pick = pick if mode == "files" else None           # {"groups": [...], "paths": [[volume, path]]} or None for everything
        self.search = search                                    # kind of files from SEARCH: look for deleted files instead of copying
        self.stopping = False
        self.cleaning, self.ending = False, None
        self.process = None
        self.speed = 0.0
        self.step = ""
        self.way, self.skipping, self.skipped = 0, False, False
        self.found = 0                                          # chosen folders that really exist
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
        if self.cleaning: self.ending = (state, message); return     # shown once everything is closed again
        self.report.update(state=state, message=message[:1000])
        self.save()
    @property
    def active(self): return self.report["state"] == "running"
    def start(self): threading.Thread(target=self._run, daemon=True).start()
    def stop(self):
        self.stopping = True
        p = self.process
        if p and p.poll() is None: p.send_signal(signal.SIGINT)

    def skip(self):
        """Give up the current way and go on with the next one."""
        self.skipping = self.skipped = True
        p = self.process
        if p and p.poll() is None: p.send_signal(signal.SIGINT)

    def _run(self):
        self.cleaning = True
        try:
            os.makedirs(self.folder, exist_ok=True)
            self.save()
            self.protect()
            (self._deleted if self.search else self._image if self.mode == "image" else self._files)()
        except Exception as e:                                   # every failure must reach the screen and the report
            self.finish("failed", str(e) or type(e).__name__)
        finally:
            forget(); self.cleaning = False
            if self.ending: self.finish(*self.ending)

    def protect(self):
        """Read-only for the kernel: from here on no program can write to the source disk."""
        protect(self.disk)

    def _image(self):
        image, mapfile = os.path.join(self.folder, IMAGE), os.path.join(self.folder, MAP)
        have = os.path.getsize(image) if os.path.exists(image) else 0
        need = self.disk.bytes - have + 200_000_000
        if self.target.free < need:
            raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden {size(need)}. Frühere Rettungen lassen sich in der Übersicht löschen.")
        close_locks(self.disk)                                   # restarting the disk would not work otherwise
        n, lost, round_good = min(self.report.get("way", 0), len(WAYS) - 1), 0, self.report["rescued_bytes"]
        while True:
            name, options, prepare = WAYS[n]
            if n == HARD: round_good = self.report["rescued_bytes"]
            self.step, self.way, self.skipping = name, n + 1, False
            self.report["way"] = n; self.save()
            if prepare == "patient": self._patient()
            if prepare == "restart": self._restart()
            if self.stopping: return self._paused()
            before = self.report["rescued_bytes"]
            if lost % 2: options = [x for x in options if x != "-R"] if "-R" in options else options + ["-R"]      # come from the other side to the spot at which the disk gave up
            block = ["-b", str(self.disk.sector)] if n else []
            code, error = self._watch(["ddrescue", "--mapfile-interval=3,30", *options, *block, self.disk.path, image, mapfile], lambda: self._read_map(mapfile))
            self._read_map(mapfile)
            if self.stopping: return self._paused()
            if self.report["rescued_bytes"] >= self.disk.bytes: break
            if code != 0 and not self.skipping:
                if self._target_gone(error): raise RuntimeError(self._reason(error))
                if self._connected(): raise RuntimeError(self._reason(error) or f"ddrescue wurde beendet (Code {code}).")
                self._find_again()
                if self.stopping: return self._paused()
                lost = 1 if self.report["rescued_bytes"] > before else lost + 1
                if lost <= 3: continue                           # the same way again; after several losses without success the next one
            lost = 0; n += 1
            if n == len(WAYS):
                if self.report["rescued_bytes"] <= round_good or self.skipping: break
                n = HARD
        bad = max(0, self.disk.bytes - self.report["rescued_bytes"])
        self.report.update(bad_bytes=bad)
        if self.report["rescued_bytes"] == 0:
            return self.finish("failed", "Von dieser Festplatte ließ sich auf keinem Weg etwas lesen. Sie braucht vermutlich ein Datenrettungslabor.")
        text = "Vollständig gerettet." if not bad else f"Gerettet bis auf {size(bad)}, die nicht lesbar waren. " + ("Einzelne Wege wurden übersprungen." if self.skipped else f"Alle {len(WAYS)} Wege wurden versucht.")
        extra = self._single_files(image)
        self.report["progress"] = 1
        self.finish("done", f"{text} {extra}".strip())

    def _deleted(self):
        """Looks for the contents of deleted files. Where the file system is known only in its free space, otherwise on the whole disk."""
        parts = [p for p in self.disk.readable_parts if p.fstype in ("vfat", "exfat", "ntfs", "ext2", "ext3", "ext4")]
        places = [(p.path, p.bytes, "wholespace" if p.fstype == "exfat" else "freespace") for p in parts] or [(self.disk.path, self.disk.bytes, "wholespace")]; mixed = any(s == "wholespace" for _, _, s in places)      # PhotoRec cannot tell free space on ExFAT
        if self.target.free < 1_000_000_000: raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei.")
        goal = os.path.join(self.folder, "Dateien"); total, before, full, kinds = sum(b for _, b, _ in places), 0, False, SEARCH[self.search][1]
        wanted = ",".join(["fileopt", "everything", "disable" if kinds else "enable"] + ([x for k in kinds for x in (k, "enable")] or ["dovecot", "disable"]))
        for path, length, space in places:
            read = lambda: int((read_file("/sys/class/block/%s/stat" % os.path.basename(path)).split() or [0] * 3)[2]) * 512
            os.makedirs(goal, exist_ok=True); start, free = read(), self.target.free; self.step = "Gelöschte Dateien werden gesucht"
            def update():
                nonlocal full
                self.report.update(rescued_bytes=max(0, start_free - self.target.free), progress=min(.99, round((before + min(length, read() - start)) / total, 4)))
                if self.target.free < 500_000_000: full = True; self.skip()
            start_free = free + self.report["rescued_bytes"]
            code, error = self._watch(["photorec", "/d", os.path.join(goal, "Fund"), "/cmd", path, f"partition_none,options,mode_ext2,{wanted},{space},search"], update)
            if self.stopping or full: break
            if code != 0 and self._target_gone(error): raise RuntimeError(self._reason(error))
            before += length
        self.skipped = False; found = sum(len([f for f in names if f != "report.xml"]) for _, _, names in os.walk(goal)); self.speed = 0
        end = " Die Zielfestplatte ist voll, es kann noch mehr geben." if full else ""
        if self.stopping: return self.finish("done" if found else "failed", f"Vorzeitig beendet. {found} Dateien wurden gefunden." if found else "Vorzeitig beendet, nichts gefunden.")
        if not found: return self.finish("done", "Es wurden keine gelöschten Dateien gefunden. Bei SSDs sind gelöschte Dateien meist sofort weg.")
        self.report["progress"] = 1; self.finish("done", f"{found} Dateien gefunden, ohne ihre alten Namen." + (" Darunter sind auch die, die noch vorhanden sind." if mixed else "") + end)

    def _paused(self): self.finish("paused", "Angehalten. Kann mit derselben Zielfestplatte fortgesetzt werden.")
    def _target_gone(self, error): return not os.path.ismount(self.target.root) or "No space" in error or "Input/output error" in error and "utfile" in error
    def _connected(self):
        """The disk is still there and still answers with its size."""
        return os.path.exists(self.disk.path) and run("blockdev", "--getsize64", self.disk.path, timeout=30)[1].strip() == str(self.disk.bytes)

    def _patient(self):
        """More time per read, for the kernel and inside the disk. Nothing of this is kept after switching off."""
        write_sys(f"/sys/block/{os.path.basename(self.disk.path)}/device/timeout", "180")
        run("smartctl", "-l", "scterc,0,0", self.disk.path, timeout=60)

    def _restart(self):
        """Disconnects the disk electronically and connects it again. Only if it can be recognised safely afterwards."""
        if not self.disk.serial or [d.serial for d in disks()].count(self.disk.serial) != 1: return
        block = f"/sys/block/{os.path.basename(self.disk.path)}"; place = os.path.realpath(block + "/device"); usb = place
        while usb.startswith("/sys/devices/") and not os.path.exists(usb + "/idVendor"): usb = os.path.dirname(usb)
        if os.path.exists(usb + "/authorized"):
            if not write_sys(usb + "/authorized", "0"): return
            time.sleep(5); write_sys(usb + "/authorized", "1")
        elif os.path.exists(place + "/reset_controller"): write_sys(place + "/reset_controller", "1"); time.sleep(3)
        elif os.path.exists(place + "/delete"): write_sys(place + "/delete", "1"); time.sleep(5)
        else: return
        self._find_again()

    def _find_again(self, seconds=600):
        """Waits until the same disk is back (perhaps under another name) and protects it again before anything is read."""
        old, step, end = self.disk, self.step, time.monotonic() + seconds
        while not self.stopping:
            for host in glob.glob("/sys/class/scsi_host/*/scan"): write_sys(host, "- - -")
            run("udevadm", "settle", timeout=20)
            try: same = [d for d in disks() if d.bytes == old.bytes and d.serial == old.serial and (old.serial or d.name == old.name)]
            except (RuntimeError, OSError, ValueError): same = []
            if len(same) == 1:
                self.disk = same[0]
                if self._connected(): self.protect(); self.step = step; self.changed(self); return
            if time.monotonic() > end: raise RuntimeError("Die Quellfestplatte ist nicht mehr verbunden. Bitte neu anschließen und die Rettung fortsetzen.")
            self.step = "Die Festplatte antwortet nicht mehr. Bitte ihr Kabel abziehen und wieder anstecken, dann geht es von selbst weiter."
            self.changed(self); time.sleep(4)

    def _single_files(self, image):
        """If the rescued file system cannot be opened, look for the files one by one inside the image. Never touches the source disk."""
        if {p.fstype for p in self.disk.parts} & CLOSED and not SECRETS: return ""
        self.step = "Das gerettete Abbild wird geprüft"; self.changed(self)
        code, out, _ = run("losetup", "--read-only", "--find", "--partscan", "--show", image)
        loop = out.strip()
        if code != 0 or not loop: return ""
        place = os.path.join(SOURCE_MOUNT, "abbild"); os.makedirs(place, exist_ok=True)
        try:
            run("udevadm", "settle", timeout=20)
            for path in glob.glob(loop + "p*") or [loop]:
                kind = run("blkid", "-p", "-o", "value", "-s", "TYPE", path)[1].strip()
                if kind in LOCKS and SECRETS: return self._decrypt(kind, path, place)
                if kind in CLOSED: return ""
                if kind == "apfs" and pool(path): return ""      # the Mac opens it, encrypted or not
                if kind not in READABLE or not self._mount(kind, path, place): continue
                try: usable = kind != "vfat" and any(x not in (".Trashes", "lost+found", "System Volume Information") for x in os.listdir(place))
                except OSError: usable = False
                usable = usable or kind == "vfat" and any(x.upper() != "EFI" for x in os.listdir(place))
                run("umount", place)
                if usable: return ""
        finally: run("losetup", "--detach", loop)
        if self.target.free < 2_000_000_000: return "Das Dateisystem ist beschädigt. Für die Suche nach einzelnen Dateien ist auf der Zielfestplatte zu wenig Platz."
        goal = os.path.join(self.folder, "Einzelne Dateien"); os.makedirs(goal, exist_ok=True)
        self.step, self.skipping = "Das Dateisystem ist beschädigt. Dateien werden einzeln gesucht", False
        def room():
            if self.target.free < 500_000_000: self.skip()
        self._watch(["photorec", "/d", os.path.join(goal, "Fund"), "/cmd", image, "partition_none,options,mode_ext2,fileopt,everything,enable,search"], room)
        found = sum(len([f for f in files if f != "report.xml"]) for _, _, files in os.walk(goal))
        if not found: return "Das Dateisystem ist beschädigt, einzelne Dateien wurden nicht gefunden."
        early = " Die Suche wurde vorzeitig beendet." if self.skipping or self.stopping else ""
        return f"Das Dateisystem ist beschädigt. {found} Dateien wurden einzeln wiederhergestellt, ohne ihre alten Namen.{early}"

    def _decrypt(self, kind, path, place):
        """The Mac cannot open BitLocker or LUKS, so the files are taken out of the finished image. Works even if the disk itself is dead by now."""
        name = OPEN + "abbild"; self.step = "Das verschlüsselte Abbild wird geöffnet"; self.changed(self)
        if not any(_open_lock(kind, path, name, x)[0] == 0 for x in SECRETS): return "Der verschlüsselte Bereich ließ sich im Abbild nicht öffnen."
        try:
            inner = "/dev/mapper/" + name; fs = run("blkid", "-p", "-o", "value", "-s", "TYPE", inner)[1].strip()
            if fs not in READABLE or fs == "apfs" or not mount_source(fs, inner, place): return "Der verschlüsselte Bereich ist geöffnet, aber sein Dateisystem ist nicht lesbar."
            try:
                s = os.statvfs(place); used = (s.f_blocks - s.f_bfree) * s.f_frsize
                if self.target.free < used + 200_000_000: return f"Für die entschlüsselten Dateien ist auf der Zielfestplatte zu wenig Platz, gebraucht werden {size(used)}."
                self.step, self.skipping = "Verschlüsselte Dateien werden aus dem Abbild geholt", False
                goal = os.path.join(self.folder, "Dateien"); os.makedirs(goal, exist_ok=True)
                code, _ = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *[x for y in SKIP for x in ("--exclude", y)], place + "/", goal + "/"], lambda: None)
                return "Die Dateien liegen zusätzlich entschlüsselt im Ordner „Dateien“." if code == 0 else "Die Dateien liegen zusätzlich entschlüsselt im Ordner „Dateien“, einige waren nicht lesbar."
            finally: run("umount", place)
        finally: run("cryptsetup", "close", name)

    def _mount(self, kind, path, root): return mount_source(kind, path, root)

    def _reason(self, error):
        if self._target_gone(error):
            return "Die Zielfestplatte ist voll oder wurde getrennt. Bitte wieder anschließen und die Rettung fortsetzen."
        if not os.path.exists(self.disk.path): return "Die Quellfestplatte ist nicht mehr verbunden. Bitte neu anschließen und die Rettung fortsetzen."
        return error.strip()[-600:]

    def _read_map(self, mapfile):
        try:
            with open(mapfile) as f: good, bad, _ = parse_map(f.read())
        except OSError: return
        if self.way > HARD: bad = max(0, self.disk.bytes - good)      # later ways mark bad areas as open again
        self.report.update(rescued_bytes=good, bad_bytes=bad, progress=max(self.report["progress"], min(0.999, round((good + bad) / max(self.disk.bytes, 1), 4))))

    def _watch(self, cmd, update):
        """Runs a program, calls `update` every 2 s and measures the speed."""
        log = os.path.join(self.folder, "protokoll.txt")
        with open(log, "ab") as err:
            begin = err.tell()
            self.process = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=err, env=dict(os.environ, LC_ALL="C.UTF-8", TERM="linux"))
            history = [(time.monotonic(), self.report["rescued_bytes"])]
            last_save = 0
            while self.process.poll() is None:
                time.sleep(2)
                if self.stopping or self.skipping: self.process.send_signal(signal.SIGINT)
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
        mounted, errors, copied_before, switch, apfs_done, locked = [], 0, 0, "", 0, False
        try:
            mac = [p for p in parts if p.fstype == "apfs"]; parts = [p for p in parts if p.fstype != "apfs"]
            for p in parts:
                root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
                if self._mount(p.fstype, p.path, root): mounted.append((p, root))
            for p in mac:
                done, lost = self._apfs(p)
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                errors += lost; apfs_done += done; locked = locked or done is False
            copied_before = self.report["rescued_bytes"]
            if self.pick and not mounted and not mac: raise RuntimeError("Das Dateisystem lässt sich nicht öffnen. Bitte „Ganze Festplatte“ wählen.")
            if self.pick and mac and not mounted:
                if not self.found: raise RuntimeError("Die ausgewählten Ordner gibt es auf dieser Festplatte nicht.")
                switch = ""
            elif locked and not apfs_done and not mounted: switch = "Die Festplatte ist mit FileVault verschlüsselt."; return
            if not self.pick and not mounted and not apfs_done: switch = "Das Dateisystem ist beschädigt und lässt sich nicht öffnen."; return
            used, chosen_ = {}, {}
            for p, root in mounted:
                chosen_[root] = picked(self.pick, p.path, folders_in(root))
                if chosen_[root] is None: s = os.statvfs(root); used[root] = (s.f_blocks - s.f_bfree) * s.f_frsize
                else: self.step = "Größe der ausgewählten Ordner wird ermittelt"; self.changed(self); used[root] = self._weigh(root, chosen_[root])
            if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
            if self.pick and not self.found: raise RuntimeError("Die ausgewählten Ordner gibt es auf dieser Festplatte nicht.")
            total = max(1, sum(used.values()))
            if self.target.free < total: raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden bis zu {size(total)}.")
            for p, root in mounted:
                if chosen_[root] == []: continue
                source = [root + "/"] if chosen_[root] is None else ["-R"] + [f"{root}/./{x}" for x in chosen_[root]]
                name = re.sub(r"[^\w\- ]+", "", p.label) or os.path.basename(p.path)
                self.step = f"Dateien von „{p.label or name}“ werden kopiert"
                goal = os.path.join(self.folder, "Dateien", name); os.makedirs(goal, exist_ok=True)
                start_free = self.target.free
                def update():
                    done = copied_before + max(0, start_free - self.target.free)
                    self.report.update(rescued_bytes=done, progress=min(0.99, round((done - apfs_done) / total, 4)))
                skip = [x for s in SKIP for x in ("--exclude", s)]
                code, error = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *skip, *source, goal + "/"], update)
                update(); copied_before = self.report["rescued_bytes"]
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                for again in range(2):                           # only what is missing is read once more
                    if code != 23 or self.stopping: break
                    self.step = f"Dateien von „{p.label or name}“, die nicht lesbar waren, werden erneut versucht"
                    code, error = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *skip, *source, goal + "/"], update)
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                errors += len(re.findall(r"^rsync: .*(?:failed|errors)", error, re.M))
                if code not in (0, 23, 24): raise RuntimeError(self._reason(error) or f"Kopieren abgebrochen (Code {code}).")
            missing = len(parts) - len(mounted) + (1 if locked else 0)
            if not self.pick and (errors or missing) and self.target.free > self.disk.bytes + 200_000_000: switch = "Nicht alle Dateien waren lesbar."; return
            notes = ([("1 Datei ließ" if errors == 1 else f"{errors} Dateien ließen") + " sich nicht kopieren (siehe protokoll.txt)"] if errors else []) + ([f"{missing} Bereich(e) nicht lesbar"] if missing else [])
            self.report["progress"] = 1
            self.finish("done", ("Dateien kopiert." if not notes else "Dateien kopiert, aber: " + ", ".join(notes) + ". Für den Rest „Ganze Festplatte“ verwenden.") + (" Gerettet wurden nur ausgewählte Ordner." if self.pick else ""))
        finally:
            for _, root in mounted: run("umount", root)
            close_locks(self.disk)
            if switch: self._instead(switch)

    def _weigh(self, root, paths):
        """Bytes in the chosen folders."""
        self.found += len(paths); total = 0
        for path in paths:
            for d, _, names in os.walk(os.path.join(root, path)):
                if self.stopping: return total
                for n in names:
                    try: total += os.lstat(os.path.join(d, n)).st_size
                    except OSError: pass
        return total

    def _apfs(self, part):
        """Copies the files of an APFS container. Returns (bytes, missing files); bytes is False if everything is encrypted."""
        self.step = "Mac-Dateisystem APFS wird gelesen"; self.changed(self); stop = lambda: self.stopping
        try: box = Apfs(part.path)
        except (ValueError, OSError, struct.error): return 0, 1
        with box, open(os.path.join(self.folder, "protokoll.txt"), "a", encoding="utf-8") as log:
            volumes = user_volumes(box.volumes); saved = lost = cloud = 0
            if volumes and all(v["locked"] for v in volumes): return False, 0
            for v in volumes:
                if self.stopping: break
                if v["locked"]: lost += 1; log.write(f"verschlüsselt: {v['name']}\n"); continue
                self.step = f"Dateien von „{v['name']}“ werden aufgelistet"; self.changed(self)
                try:
                    box.open(v); only = picked(self.pick, f"{part.path}:{v['name']}", box.folders)
                    if only is not None:
                        self.found += len(only)
                        if not only: continue
                    files = [f for f in box.files(stop) if not re.match(r"(\.Trashes|\.Spotlight-V100|\.fseventsd|\.DocumentRevisions-V100|private/var/vm)(/|$)", f[0]) and (only is None or any(not x or f[0].startswith(x + "/") for x in only))]
                except (ValueError, struct.error): lost += 1; log.write(f"nicht lesbar: {v['name']}\n"); continue
                if box.broken: lost += box.broken; log.write(f"beschädigte Stellen im Verzeichnis von {v['name']}: {box.broken}\n")
                total = saved + sum(f[3] for f in files); names = set(); last, begin = 0, (time.monotonic(), saved)
                if self.target.free < total - saved: raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden bis zu {size(total - saved)}.")
                self.step = f"Dateien von „{v['name']}“ werden kopiert"; goal = os.path.join(self.folder, "Dateien", safe_name(v["name"])); os.makedirs(goal, exist_ok=True)
                for f in files:
                    if self.stopping: break
                    name = safe_name(f[0]); root, end = os.path.splitext(name); n = 1
                    while name.casefold() in names: n += 1; name = f"{root} ({n}){end}"      # two names can become the same one on ExFAT
                    names.add(name.casefold())
                    try:
                        if self._copy_one(box, f, os.path.join(goal, name)): saved += f[3]
                        elif not self.stopping: lost += 1; log.write(f"nicht vollständig: {f[0]}\n")
                    except Gone: cloud += 1; log.write(f"nur in iCloud: {f[0]}\n")
                    now = time.monotonic()
                    if now - last > 1:
                        last = now; self.speed = (saved - begin[1]) / max(1, now - begin[0])
                        self.report.update(rescued_bytes=saved, progress=min(0.99, round(saved / max(1, total), 4))); self.changed(self)
            if not volumes: lost += 1
        self.report["rescued_bytes"] = saved; self.save(); return saved, lost

    def _copy_one(self, box, file, new):
        """One file, up to three attempts; an incomplete one is kept, because half a file is better than none."""
        length, changed = file[3], file[4]
        for attempt in range(3):
            try:
                os.makedirs(os.path.dirname(new), exist_ok=True)
                if length and os.path.exists(new) and os.path.getsize(new) == length and int(os.path.getmtime(new)) // 2 == changed // 2: return True
                with open(new, "wb") as f: good = box.copy(file, f, lambda: self.stopping)
                if good: os.utime(new, (changed, changed)); return True
            except InterruptedError: return False
            except Gone: os.remove(new); raise
            except (ValueError, struct.error, zlib.error, IndexError): pass
            except OSError as e:
                if e.errno in (28, 30, 5): raise RuntimeError(self._reason(str(e)) if e.errno != 28 else "Die Zielfestplatte ist voll.")
                return False
            if not os.path.exists(self.disk.path): return False
        return False

    def _instead(self, why):
        """Copying files was not enough, so the whole disk is rescued with all ways."""
        if self.target.free < self.disk.bytes + 200_000_000: raise RuntimeError(f"{why} Für die ganze Festplatte ist auf „{self.target.name}“ zu wenig Platz, gebraucht werden {size(self.disk.bytes)}.")
        self.mode = "image"; self.report.update(mode="image", rescued_bytes=0, bad_bytes=0, progress=0, way=0)
        self.step = f"{why} Jetzt wird die ganze Festplatte gerettet"; self.save(); self._image()


# ---------------------------------------------------------------- reports to the workshop database

FIELDS = ("key", "title", "machine", "disk", "disk_serial", "disk_bytes", "health", "health_detail", "mode", "state", "progress",
          "rescued_bytes", "bad_bytes", "target", "folder", "message")


class Reporter:
    """Sends reports in the background. Without a connection they stay on the target drive and are sent later."""
    def __init__(self, access, status):
        self.access, self.status = access, status               # status(connected, text) from the reporter thread
        self.token = self.location = self.stick = None
        self.owner = ""                                         # location that took this computer in OS Studio; its reports go there
        self.central = {}                                       # reports sent before that: they belong to no location yet
        self.label = ""
        self.records, self.queue = {}, {}
        self.lock, self.wake = threading.Lock(), threading.Event()
        self.on_sent = lambda report: None
        self.on_update = lambda record: None                    # a newer program version is on the server
        self.update_check = False; self.checked_update = False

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
        self.token, self.stick, self.location, self.label = a["token"], a["record"]["id"], a["record"]["location"], a["record"].get("label", "")

    def send(self, report):
        table = report.get("table", "rescue_jobs"); records = f"/api/collections/{table}/records"
        body, key = {k: report[k] for k in (CHECK_FIELDS if table == "rescue_checks" else FIELDS) if k in report}, report["key"]
        if key not in self.records:
            query = urllib.parse.urlencode({"filter": f"key='{key}'", "perPage": 1})
            items = self.call("GET", records + "?" + query)["items"]
            if items: self.records[key] = items[0]["id"]
        if key in self.records:
            body.pop("key")
            if self.owner: body["location"] = self.owner        # a report moves along when a location takes the computer
            self.call("PATCH", f"{records}/{self.records[key]}", body)
        else:
            body.update(stick=self.stick, location=self.owner)
            self.records[key] = self.call("POST", records, body)["id"]
        if self.owner: self.central.pop(key, None)
        else: self.central[key] = report

    def erased(self, key):
        """The rescued data was deleted: correct the report, if it is still there and belongs to this stick."""
        try:
            items = self.call("GET", "/api/collections/rescue_jobs/records?" + urllib.parse.urlencode({"filter": f"key='{key}' && stick='{self.stick}'", "perPage": 1}))["items"]
            if items: self.call("PATCH", "/api/collections/rescue_jobs/records/" + items[0]["id"], dict(rescued_bytes=0, message="Die geretteten Daten wurden gelöscht."))
        except Exception: pass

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
            self.status(True, "Verbunden mit " + ("der Zentral-Datenbank" if not self.owner else self.owner == self.location and self.access.get("location") or "dem zugeordneten Standort"))
            if self.update_check and not self.checked_update:
                self.checked_update = True
                try:
                    record = program_update(self.call)
                    if record: self.on_update(record)
                except Exception: pass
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


# ---------------------------------------------------------------- tools: checks, cloning, erasing. Their reports go to OS Studio as well

CHECK_FIELDS = ("key", "kind", "title", "machine", "serial", "state", "progress", "message", "data")
UEFI = "/sys/firmware/efi"


class Stopped(Exception): pass


def read_file(path):
    try:
        with open(path, errors="replace") as f: return f.read().strip()
    except OSError: return ""


def serial_number():
    s = read_file("/sys/class/dmi/id/product_serial")
    return "" if s.lower() in ("", "none", "default string", "to be filled by o.e.m.", "system serial number", "not specified", "0") else s[:80]


def same_disk(old):
    """The disk as it is connected now. Anything else than exactly the chosen one ends here, before the first byte is written."""
    found = [d for d in disks() if d.path == old.path and d.serial == old.serial and d.bytes == old.bytes and d.name == old.name]
    if len(found) != 1: raise RuntimeError("Die gewählte Festplatte ist nicht mehr dieselbe oder nicht mehr angeschlossen. Es wurde nichts verändert.")
    return found[0]


def writable(old):
    """Makes the chosen disk free for writing. Only for cloning, erasing, the Windows repair and putting files back, never for a rescue."""
    disk = same_disk(old); close_locks(disk)
    if any(p.label.startswith("RESCUE") for p in disk.parts): raise RuntimeError("Das ist der Rettungs-Stick selbst. Es wurde nichts verändert.")
    for p in disk.parts:
        for m in p.mounts:
            if run("umount", m)[0] != 0: raise RuntimeError(f"„{disk.name}“ wird gerade benutzt. Es wurde nichts verändert.")
    for path in dict.fromkeys([disk.path] + [p.path for p in disk.parts]): run("blockdev", "--setrw", path)
    if run("blockdev", "--getro", disk.path)[1].strip() == "1": raise RuntimeError(f"„{disk.name}“ ist schreibgeschützt.")
    return disk


def rotating(disk): return read_file(f"/sys/block/{os.path.basename(disk.path)}/queue/rotational") == "1"


class Task:
    """A tool at work, in its own thread. `report` has the shape for the workshop database: facts and results for the screen and the PDF."""
    kind, name = "", ""
    def __init__(self, title, changed, disk=None):
        self.changed, self.disk, self.stopping, self.process, self.step, self.speed, self.left = changed, disk, False, None, "", 0.0, None
        self.report = dict(table="rescue_checks", key=secrets.token_hex(8), kind=self.kind, title=title.strip()[:120], machine=machine(), serial=serial_number(), state="running", progress=0, message="", data={"facts": [], "results": []})

    @property
    def active(self): return self.report["state"] == "running"
    def start(self): threading.Thread(target=self._run, daemon=True).start()
    def fact(self, name, value):
        if value: self.report["data"]["facts"] = [x for x in self.report["data"]["facts"] if x[0] != name] + [[name, str(value)[:200]]]
    def add(self, name, level, detail=""):
        self.report["data"]["results"] = [x for x in self.report["data"]["results"] if x[0] != name] + [[name, level, str(detail)[:300]]]; self.changed(self)
    def about(self, disk):
        self.fact("Festplatte", disk.name); self.fact("Seriennummer der Festplatte", disk.serial); self.fact("Größe", size(disk.bytes))
    def at(self, share, step=None):
        self.report["progress"] = round(min(0.999, max(0, share)), 4)
        if step: self.step = step
        self.changed(self)
    def finish(self, state, message):
        self.report.update(state=state, message=message[:1000], progress=1 if state == "done" else self.report["progress"]); self.changed(self)
    def stop(self):
        self.stopping = True; p = self.process
        if p and p.poll() is None: p.send_signal(signal.SIGINT); threading.Timer(4, lambda: p.poll() is None and p.terminate()).start()      # for programs that do not listen
    def check(self):
        if self.stopping: raise Stopped()
    def _run(self):
        try: self._work()
        except Stopped: self.finish("stopped", self.stopped())
        except Exception as e: self.finish("failed", str(e) or type(e).__name__)
    def stopped(self): return "Abgebrochen."
    def _call(self, cmd, update=lambda: None, line=None, pause=1.0):
        """Runs a program and calls `update` regularly; `line` gets every line of its output."""
        with tempfile.TemporaryFile("w+", errors="replace") as log:
            self.process = p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if line else log, stderr=subprocess.STDOUT if not line else log, text=True, errors="replace", env=dict(os.environ, LC_ALL="C.UTF-8", TERM="linux"))
            if line:
                for text in p.stdout: line(text.rstrip("\n"))
            while p.poll() is None: time.sleep(pause); update()
            self.check(); log.seek(0); return p.returncode, log.read()


# ---- what kind of computer is this

def memory_modules(text):
    """[(bytes, description)] from `dmidecode -t memory`."""
    found = []
    for block in text.split("\n\n"):
        if "Memory Device" not in block or "Mapped Address" in block: continue
        v = dict(x.strip().split(": ", 1) for x in block.split("\n") if ": " in x)
        m = re.match(r"(\d+) (MB|GB)", v.get("Size", ""))
        if not m: continue
        known = [x for x in (v.get("Type"), v.get("Configured Memory Speed") or v.get("Speed")) if x and x != "Unknown"]
        found.append((int(m[1]) * (1 << 30 if m[2] == "GB" else 1 << 20), " ".join(known)))
    return found


def battery(root="/sys/class/power_supply"):
    """(level, text) of the first battery, None without one."""
    for path in sorted(glob.glob(root + "/*")):
        if read_file(path + "/type") != "Battery" or read_file(path + "/scope") == "Device": continue
        def number(*names):
            for n in names:
                x = read_file(f"{path}/{n}")
                if x.isdigit() and int(x): return int(x)
        full, new, cycles = number("energy_full", "charge_full"), number("energy_full_design", "charge_full_design"), number("cycle_count")
        if not full or not new: return "unknown", "Zustand nicht lesbar"
        share = round(100 * full / new); level = "good" if share >= 80 else "warning" if share >= 60 else "bad"
        return level, f"{min(share, 100)} % der ursprünglichen Kapazität" + (f" · {cycles} Ladezyklen" if cycles else "")
    return None


def charge(root="/sys/class/power_supply"):
    """Percent the battery is charged, None without one."""
    for path in sorted(glob.glob(root + "/*")):
        x = read_file(path + "/capacity")
        if read_file(path + "/type") == "Battery" and read_file(path + "/scope") != "Device" and x.isdigit(): return int(x)


def graphics(text):
    """Names of the graphics chips from `lspci -mm`."""
    found = []
    for line in text.splitlines():
        x = re.findall(r'"([^"]*)"', line)
        if len(x) >= 3 and ("VGA" in x[0] or "3D" in x[0] or "Display" in x[0]): found.append(re.sub(r"\s*\(rev.*|Corporation |Advanced Micro Devices, Inc\. |\[AMD/ATI\] ", "", f"{x[1]} {x[2]}"))
    return found


def profile(all_disks, health_of):
    """Facts about this computer for the workshop: nothing about its user, no key of any licence."""
    dmi = lambda n: read_file("/sys/class/dmi/id/" + n)
    facts = [["Modell", machine()], ["Seriennummer", serial_number()]]
    cpu = re.search(r"^model name\s*: (.+)$", read_file("/proc/cpuinfo"), re.M)
    if cpu: name = re.sub(r"\((R|TM)\)|CPU |Processor|\s*@.*", "", cpu[1]).strip(); facts.append(["Prozessor", f"{name} · {os.cpu_count()} Kerne"])
    modules = memory_modules(run("dmidecode", "-t", "memory")[1]); total = sum(b for b, _ in modules)
    if not total:
        m = re.search(r"MemTotal:\s+(\d+)", read_file("/proc/meminfo")); total = -(-int(m[1]) // (1 << 20)) << 30 if m else 0      # the system itself hides a part
    if total: facts.append(["Arbeitsspeicher", f"{round(total / (1 << 30))} GB" + (f" · {len(modules)} × {modules[0][1]}".rstrip(" ×") if modules else "")])
    chips = graphics(run("lspci", "-mm")[1])
    if chips: facts.append(["Grafik", ", ".join(chips)[:200]])
    for i, d in enumerate(all_disks[:6]):
        level, _ = health_of.get(d.path, ("unknown", "")); word = {"good": "in Ordnung", "warning": "auffällig", "bad": "defekt"}.get(level)
        facts.append(["Festplatte" + (f" {i + 1}" if len(all_disks) > 1 else ""), " · ".join(x for x in (d.name, size(d.bytes), d.serial, word) if x)])
    b = battery()
    if b: facts.append(["Akku", b[1]])
    facts.append(["Firmware", " · ".join(x for x in (dmi("bios_version"), dmi("bios_date"), "UEFI" if os.path.isdir(UEFI) else "BIOS") if x)])
    if os.path.exists("/sys/firmware/acpi/tables/MSDM"): facts.append(["Windows-Lizenz", "Im Gerät hinterlegt"])
    return [f for f in facts if f[1]]


class Profile(Task):
    kind, name = "profile", "Geräte-Steckbrief"
    def __init__(self, title, changed, facts): super().__init__(title, changed); self.report["data"]["facts"] = facts
    def _work(self): self.finish("done", "Steckbrief gespeichert.")


# ---- quick hardware test

class HardwareTest(Task):
    """The automatic part. Keyboard, screen and sound need a person: the window adds them and calls complete()."""
    kind, name = "test", "Hardware-Test"
    SECONDS = 45
    def __init__(self, title, changed, facts, all_disks):
        super().__init__(title, changed); self.disks, self.automatic = all_disks, True; self.report["data"]["facts"] = facts
    def _work(self):
        steps = [self._memory, self._processor, self._disks, self._battery, self._connections]
        for i, step in enumerate(steps): self.check(); self.at((0, .4, .62, .85, .92)[i]); step()
        self.automatic = False; self.at(.96, "Jetzt bist du dran: Tastatur, Bildschirm und Ton")
    def _stress(self, name, begin, share, seconds, *what):
        start, hot = time.monotonic(), [0]
        def update():
            hot[0] = max(hot[0], temperature()); self.at(begin + share * min(1, (time.monotonic() - start) / seconds))
        code, text = self._call(["stress-ng", *what, "--verify", "--timeout", f"{seconds}s"], update)
        if code == 2 or re.search(r"\bfail:", text): return "bad", hot[0]
        return ("good" if code == 0 else "unknown"), hot[0]
    def _memory(self):
        self.step = "Arbeitsspeicher wird geprüft"; m = re.search(r"MemAvailable:\s+(\d+)", read_file("/proc/meminfo")); free = int(m[1]) // 1024 if m else 1024
        workers = min(4, os.cpu_count() or 1); level, _ = self._stress("Arbeitsspeicher", 0, .4, self.SECONDS, "--vm", str(workers), "--vm-bytes", f"{max(64, free * 6 // 10 // workers)}M", "--vm-method", "all")
        self.add("Arbeitsspeicher", level, {"good": f"{self.SECONDS} Sekunden ohne Fehler", "bad": "Speicherfehler gefunden. Speicherriegel einzeln prüfen."}.get(level, "Test war hier nicht möglich"))
    def _processor(self):
        self.step = "Prozessor und Kühlung werden geprüft"; level, hot = self._stress("Prozessor", .4, .22, 25, "--cpu", "0")
        if level == "good" and hot >= 95: level = "warning"
        text = {"good": "Rechnet fehlerfrei", "warning": "Wird sehr heiß, Lüfter und Wärmeleitpaste prüfen", "bad": "Rechenfehler unter Last"}.get(level, "Test war hier nicht möglich")
        self.add("Prozessor", level, text + (f" · höchstens {hot} °C" if hot else ""))
    def _disks(self):
        for i, d in enumerate(self.disks[:6]):
            self.check(); self.step = f"„{d.name}“ wird geprüft"; self.changed(self); level, text = health(d); begin = time.monotonic()
            code, _, _ = run("dd", "if=" + d.path, "of=/dev/null", "bs=4M", f"count={max(1, min(64, d.bytes >> 22))}", "iflag=direct", timeout=60); speed = min(256 << 20, d.bytes) / max(.01, time.monotonic() - begin)
            if code != 0: level, text = "bad", "Lesefehler am Anfang der Festplatte · " + text
            else: text += f" · liest {size(speed)}/s"
            self.add("Festplatte" + (f" {i + 1}" if len(self.disks) > 1 else ""), level, f"{d.name}: {text}")
        if not self.disks: self.add("Festplatte", "bad", "Keine Festplatte gefunden")
    def _battery(self):
        b = battery()
        if b: self.add("Akku", *b)
    def _connections(self):
        nets = [os.path.dirname(x) for x in glob.glob("/sys/class/net/*/device")]; wifi = [n for n in nets if os.path.isdir(n + "/wireless")]
        here = [x for x, on in (("Netzwerkanschluss", len(nets) > len(wifi)), ("WLAN", wifi), ("Bluetooth", glob.glob("/sys/class/bluetooth/*")), ("Kamera", glob.glob("/dev/video*"))) if on]
        self.add("Anschlüsse", "good" if here else "warning", "Erkannt: " + ", ".join(here) if here else "Weder Netzwerk noch WLAN erkannt")
    def stop(self):
        super().stop()
        if not self.automatic and self.active: self.finish("stopped", self.stopped())
    def complete(self):
        levels = [x[1] for x in self.report["data"]["results"]]; bad = levels.count("bad"); odd = levels.count("warning")
        self.finish("done", ("1 Fehler gefunden." if bad == 1 else f"{bad} Fehler gefunden.") if bad else "Keine Fehler, aber Auffälligkeiten." if odd else "Alles in Ordnung.")


class Intake(HardwareTest):
    """Annahme-Check: Steckbrief, Schnelltest und der Zustand aller Festplatten in einem Bericht. Der Beweis, was bei der Annahme schon defekt war. Läuft ganz von allein, nichts wird verändert."""
    kind, name = "intake", "Annahme-Check"
    SECONDS = 20
    def _work(self):
        steps = [self._memory, self._processor, self._disks, self._battery, self._connections]
        for i, step in enumerate(steps): self.check(); self.at((0, .4, .62, .85, .92)[i]); step()
        self.complete()


def temperature():
    """Hottest processor sensor in °C, 0 if there is none."""
    best = 0
    for h in glob.glob("/sys/class/hwmon/hwmon*"):
        if read_file(h + "/name") in ("coretemp", "k10temp", "zenpower", "applesmc"):
            for t in glob.glob(h + "/temp*_input"):
                x = read_file(t)
                if x.isdigit() and 10_000 < int(x) < 125_000: best = max(best, int(x) // 1000)
    return best


def play_test_tone():
    """A tone on the left, then on the right."""
    for name in ("Master", "Speaker", "Headphone", "PCM"): run("amixer", "-q", "sset", name, "75%", "unmute", timeout=5)
    return all([run("speaker-test", "-t", "sine", "-f", "440", "-c", "2", "-s", str(i), "-l", "1", timeout=12)[0] in (0, 124) for i in (1, 2)])


# ---- cloning

class Clone(Task):
    """Old disk → new disk, sector by sector. The new one is overwritten completely."""
    kind, name = "clone", "Platte klonen"
    GROWABLE = {"ntfs": "NTFS", "ext2": "ext2", "ext3": "ext3", "ext4": "ext4", "btrfs": "Btrfs", "xfs": "XFS"}
    def __init__(self, source, target, title, changed, grow=False): super().__init__(title, changed, source); self.target, self.grow = target, grow
    @staticmethod
    def problem(source, target):
        if source.path == target.path: return "Alte und neue Festplatte müssen verschieden sein."
        if target.bytes < source.bytes: return f"Zu klein: Die neue Festplatte braucht mindestens {size(source.bytes)}."
        if target.sector != source.sector: return "Die Festplatten haben unterschiedliche Sektorgrößen, eine Kopie würde nicht starten."
    def stopped(self): return "Abgebrochen. Die neue Festplatte ist unvollständig und so nicht benutzbar."
    def _work(self):
        why = self.problem(self.disk, self.target)
        if why: raise RuntimeError(why)
        self.about(self.disk); self.step = "Festplatten werden vorbereitet"; self.changed(self)
        source = same_disk(self.disk); close_locks(source); protect(source); target = writable(self.target); total = source.bytes
        self.fact("Neue Festplatte", " · ".join(x for x in (target.name, size(target.bytes), target.serial) if x)); history = []
        with tempfile.TemporaryDirectory() as place:
            mapfile = os.path.join(place, "karte"); good = bad = 0
            def update():
                nonlocal good, bad
                try:
                    with open(mapfile) as f: good, bad, _ = parse_map(f.read())
                except OSError: return
                now = time.monotonic(); history.append((now, good)); del history[:-30]
                self.speed = max(0, (good - history[0][1]) / max(1, now - history[0][0])); self.left = (total - good - bad) / self.speed if self.speed > 1 else None; self.at(.97 * (good + bad) / total)
            for step, options in (("Festplatte wird kopiert", ["-n"]), ("Schlecht lesbare Stellen werden noch einmal versucht", ["-d", "-r1"])):
                self.step = step; code, text = self._call(["ddrescue", "--force", "--mapfile-interval=2,10", *options, source.path, target.path, mapfile], update, pause=2); update(); self.check()
                if code != 0: raise RuntimeError(text.strip()[-500:] or "Das Kopieren wurde abgebrochen.")
                if good >= total: break
        lost = total - good; self.speed, self.left = 0, None; run("blockdev", "--flushbufs", target.path, timeout=300)
        if good == 0: raise RuntimeError("Von der alten Festplatte ließ sich nichts lesen. Bitte „Festplatte retten“ verwenden.")
        self.at(.98, "Kopie wird mit Stichproben verglichen"); wrong = 0
        if not lost:
            wrong = different(source.path, target.path, total, self.check)
            if wrong: raise RuntimeError(f"Die Kopie stimmt an {wrong} geprüften Stellen nicht mit dem Original überein. Die neue Festplatte ist vermutlich defekt.")
        if run("blkid", "-p", "-o", "value", "-s", "PTTYPE", target.path)[1].strip() == "gpt" and target.bytes > total: run("sgdisk", "-e", target.path)
        run("partprobe", target.path); self.fact("Kopiert", size(good)); self.add("Kopie", "warning" if lost else "good", f"{size(lost)} waren nicht lesbar" if lost else "Vollständig, Stichproben stimmen überein")
        extra = self._grow(target) if self.grow and target.bytes - total > 5e9 and not lost else (f"Auf der neuen Festplatte sind {size(target.bytes - total)} noch frei und lassen sich in Windows oder macOS dazunehmen." if target.bytes - total > 5e9 else "")
        self.finish("done", (f"Kopiert bis auf {size(lost)}, die nicht lesbar waren." if lost else "Vollständig kopiert und geprüft.") + (" " + extra if extra else ""))

    def _grow(self, target):
        """Nutzt den freien Platz am Ende einer größeren neuen Platte: vergrößert die letzte Datenpartition auf die volle Größe. Partitionen werden nicht verschoben, es wird nichts gelöscht."""
        self.at(.99, "Freier Platz wird genutzt"); self.changed(self)
        try:
            base = os.path.basename(target.path); total_sectors = target.bytes // 512; parts = []
            for name in sorted(os.listdir(f"/sys/block/{base}")):
                place = f"/sys/block/{base}/{name}"
                if not name.startswith(base) or not os.path.exists(place + "/start"): continue
                start, length, num = int(read_file(place + "/start") or 0), int(read_file(place + "/size") or 0), int(read_file(place + "/partition") or 0)
                path = "/dev/" + name; fs = run("blkid", "-p", "-o", "value", "-s", "TYPE", path)[1].strip()
                if num: parts.append(dict(path=path, start=start, end=start + length, fs=fs, num=num))
            if not parts: return "Die Partitionen der neuen Festplatte waren nicht lesbar, der freie Platz wurde nicht dazugenommen."
            data = [p for p in parts if p["fs"] in self.GROWABLE]
            if not data: return f"Auf der neuen Festplatte sind {size(target.bytes - total)} frei. Das Dateisystem lässt sich hier nicht automatisch vergrößern; in Windows oder macOS geht es von Hand."
            last = max(data, key=lambda p: p["end"])
            if any(p["end"] > last["end"] for p in parts):
                return f"Auf der neuen Festplatte sind {size(target.bytes - total)} frei. Dahinter liegt noch eine weitere Partition (z. B. eine Windows-Wiederherstellung), darum wurde der Platz nicht automatisch dazugenommen. In Windows per Datenträgerverwaltung geht es von Hand."
            if (total_sectors - last["end"]) * 512 < 300_000_000: return "Vollständig kopiert und geprüft."
            code, _, err = run("parted", "-s", target.path, "resizepart", str(last["num"]), "100%", timeout=120)
            if code != 0: return f"Die Partition ließ sich nicht erweitern, der freie Platz blieb ungenutzt. ({err.strip()[-120:]})"
            run("partprobe", target.path, timeout=120); run("udevadm", "settle", timeout=20)
            fs, dev = last["fs"], last["path"]
            if fs == "ntfs": ok = run("ntfsresize", "-f", "-b", dev, timeout=3600)[0] == 0
            elif fs in ("ext2", "ext3", "ext4"): run("e2fsck", "-f", "-y", dev, timeout=3600); ok = run("resize2fs", dev, timeout=3600)[0] == 0
            else: ok = self._grow_mounted(fs, dev)
            run("sync", timeout=300)
            if not ok: return f"Die Partition wurde vergrößert, aber das Dateisystem ({self.GROWABLE[fs]}) ließ sich nicht erweitern. Das lässt sich im Betriebssystem nachholen."
            self.fact("Vergrößert", f"{self.GROWABLE[fs]} auf {size(target.bytes - last['start'] * 512)}"); self.add("Freier Platz", "good", "Der freie Platz der neuen Festplatte wurde dazugenommen")
            return "Der freie Platz der neuen Festplatte wurde automatisch dazugenommen."
        except (OSError, ValueError) as e:
            return f"Auf der neuen Festplatte sind {size(target.bytes - total)} frei; sie ließen sich nicht automatisch dazunehmen ({e})."

    def _grow_mounted(self, fs, dev):
        """Btrfs und XFS lassen sich nur im eingehängten Zustand vergrößern."""
        place = os.path.join(NEW, "wachsen"); os.makedirs(place, exist_ok=True)
        if run("mount", "-t", fs, dev, place)[0] != 0: return False
        try: return run(*(["btrfs", "filesystem", "resize", "max", place] if fs == "btrfs" else ["xfs_growfs", place]), timeout=3600)[0] == 0
        finally: run("umount", place, timeout=300)


def image_backups(all_disks):
    """Full-disk images saved earlier (rescue mode „Ganze Festplatte“) that can be written back: [{key, title, disk, disk_bytes, started, bytes, target, part, complete}], newest first."""
    found = []
    def use(t):
        rows = []
        for folder, r in saved_reports(t.root):
            if r.get("mode") != "image" or not os.path.exists(os.path.join(folder, IMAGE)) or not r.get("disk_bytes"): continue
            rows.append(dict(key=r["key"], title=str(r.get("title") or ""), disk=str(r.get("disk") or ""), disk_bytes=int(r.get("disk_bytes") or 0), disk_serial=str(r.get("disk_serial") or ""),
                             started=r.get("started") or 0, bytes=os.path.getsize(os.path.join(folder, IMAGE)), target=t.name, part=t.part, complete=not r.get("bad_bytes")))
        return rows
    for d in all_disks:
        for p in d.parts:
            if p.fstype in WRITABLE: found += _look_inside(p, use) or []
    return sorted(found, key=lambda x: -x["started"])


class WriteImage(Task):
    """Writes a saved full-disk image back onto a disk, sector by sector. The disk is overwritten completely. The drive that holds the image is only read."""
    kind, name = "backup", "Abbild zurückspielen"
    def __init__(self, source_part, backup, disk, title, changed): super().__init__(title, changed, disk); self.source_part, self.backup = source_part, backup
    @staticmethod
    def problem(disk, source_part, disk_bytes):
        if any(p.label.startswith("RESCUE") for p in disk.parts): return "Das ist der Rettungs-Stick."
        if disk.path == source_part.disk.path: return "Auf dieser Festplatte liegt das Abbild selbst."
        if disk.bytes < disk_bytes: return f"Zu klein für dieses Abbild: Es braucht mindestens {size(disk_bytes)}."
    def stopped(self): return "Abgebrochen. Die Festplatte ist unvollständig beschrieben und so nicht benutzbar."
    def _work(self):
        self.about(self.disk); self.step = "Abbild und Festplatte werden vorbereitet"; self.changed(self)
        src = next((p for p in same_disk(self.source_part.disk).parts if p.path == self.source_part.path), None)
        if not src: raise RuntimeError("Die Festplatte mit dem Abbild ist nicht mehr angeschlossen.")
        root = os.path.join(TARGET_MOUNT, os.path.basename(src.path)); own = not os.path.ismount(root)
        if own:
            os.makedirs(root, exist_ok=True)
            if run("mount", "-t", src.fstype, "-o", "ro,noatime", src.path, root)[0] != 0: raise RuntimeError("Die Festplatte mit dem Abbild lässt sich nicht lesen.")
        try:
            folder = next((f for f, r in saved_reports(root) if r.get("key") == self.backup["key"]), None)
            image = os.path.join(folder or "", IMAGE); total = self.backup["disk_bytes"]
            if not folder or not os.path.exists(image): raise RuntimeError("Das Abbild ist nicht mehr da. Bitte neu auswählen.")
            why = self.problem(same_disk(self.disk), src, total)
            if why: raise RuntimeError(why)
            target = writable(self.disk); self.fact("Abbild von", " · ".join(x for x in (self.backup["disk"], size(total)) if x)); self.fact("Zurückgespielt auf", " · ".join(x for x in (target.name, size(target.bytes), target.serial) if x))
            with tempfile.TemporaryDirectory() as place:
                mapfile = os.path.join(place, "karte"); history = []; done = [0]
                def update():
                    try:
                        with open(mapfile) as f: good, _, _ = parse_map(f.read())
                    except OSError: return
                    done[0] = good; now = time.monotonic(); history.append((now, good)); del history[:-30]
                    self.speed = max(0, (good - history[0][1]) / max(1, now - history[0][0])); self.left = (total - good) / self.speed if self.speed > 1 else None; self.at(.95 * min(1, good / max(1, total)))
                self.step = "Abbild wird auf die Festplatte geschrieben"
                code, text = self._call(["ddrescue", "--force", "--mapfile-interval=2,10", image, target.path, mapfile], update, pause=2); update(); self.check()
                if code != 0: raise RuntimeError(text.strip()[-500:] or "Das Zurückspielen wurde abgebrochen.")
            self.speed, self.left = 0, None; run("blockdev", "--flushbufs", target.path, timeout=300)
            self.at(.97, "Ergebnis wird mit Stichproben geprüft")
            try: wrong = different(image, target.path, total, self.check)
            except OSError: wrong = -1
            if wrong > 0: raise RuntimeError(f"Das Ergebnis stimmt an {wrong} geprüften Stellen nicht mit dem Abbild überein. Die Festplatte ist vermutlich defekt.")
            if run("blkid", "-p", "-o", "value", "-s", "PTTYPE", target.path)[1].strip() == "gpt" and target.bytes > total: run("sgdisk", "-e", target.path)
            run("partprobe", target.path, timeout=120)
            self.add("Zurückspielen", "good", "Vollständig geschrieben" + ("" if wrong == 0 else ", Stichproben nicht prüfbar"))
            if not self.backup.get("complete"): self.add("Abbild", "warning", "Das Abbild war unvollständig (einzelne Bereiche waren beim Sichern nicht lesbar). Diese Stellen fehlen auch jetzt.")
            self.finish("done", "Das Abbild ist auf der Festplatte." + (f" Es sind noch {size(target.bytes - total)} frei, die sich in Windows oder macOS dazunehmen lassen." if target.bytes - total > 5e9 else ""))
        finally:
            if own: run("umount", root, timeout=600)


BLOCK = 4 << 20

ZEROS = bytes(BLOCK)
def empty(data): return data == ZEROS[:len(data)]


def spots(total, count=200):
    """Offsets for samples: beginning, end and random places in between."""
    last = max(0, (total - 1) // BLOCK); return sorted({0, last} | {secrets.randbelow(last + 1) for _ in range(count)})


class Raw:
    """A disk opened past the memory cache, so what is checked really comes from the disk."""
    def __init__(self, path, write=False):
        self.fd = os.open(path, (os.O_RDWR if write else os.O_RDONLY) | getattr(os, "O_DIRECT", 0)); self.memory = mmap.mmap(-1, BLOCK)
    def read(self, offset, length):
        view = memoryview(self.memory)[:length]
        try:
            if os.preadv(self.fd, [view], offset) != length: raise OSError(5, "Lesefehler")
            return bytes(view)
        finally: view.release()
    def write(self, offset, data):
        self.memory[:len(data)] = data; view = memoryview(self.memory)[:len(data)]; done = 0
        try:
            while done < len(data):
                n = os.pwrite(self.fd, view[done:], offset + done)
                if n <= 0: raise OSError(5, "Schreibfehler")
                done += n
        finally: view.release()
    def close(self): os.close(self.fd); self.memory.close()


def different(a, b, total, check=lambda: None):
    """How many of the sampled places differ."""
    one, two, wrong = Raw(a), Raw(b), 0
    try:
        for i in spots(total):
            check(); n = min(BLOCK, total - i * BLOCK); wrong += one.read(i * BLOCK, n) != two.read(i * BLOCK, n)
    finally: one.close(); two.close()
    return wrong


# ---- erasing

class Erase(Task):
    """Overwrites a whole disk and checks it. The report is the proof for the customer, so it only says what was really done."""
    kind, name = "erase", "Sicher löschen"
    def __init__(self, disk, thorough, title, changed): super().__init__(title, changed, disk); self.thorough = thorough
    def stopped(self): return "Abgebrochen. Die Festplatte ist nur teilweise gelöscht, es können noch Daten darauf sein."
    def _work(self):
        self.step = "Festplatte wird vorbereitet"; self.changed(self); disk = writable(self.disk); self.about(disk); self.fact("Beginn", time.strftime("%d.%m.%Y %H:%M")); done, ssd = [], not rotating(disk)
        hidden = re.search(r"max sectors\s*=\s*(\d+)/(\d+)", run("hdparm", "-N", disk.path)[1]) if not disk.path.startswith("/dev/nvme") else None
        built_in = disk.path.startswith("/dev/nvme") and self._command(disk)
        if built_in: done.append("Löschbefehl der SSD (NVMe Format)")
        if not built_in or self.thorough or not self._empty(disk):
            passes = (["Zufallsdaten"] if self.thorough else []) + ["Nullen"]
            for i, what in enumerate(passes): self._fill(disk, what, i * .8 / len(passes), .8 / len(passes)); done.append(f"mit {what} überschrieben")
        self._verify(disk); done.append("vollständig geprüft" if self.thorough else "mit Stichproben geprüft")
        if ssd and not built_in and run("blkdiscard", "-f", disk.path, timeout=600)[0] == 0: done.append("alle Speicherzellen freigegeben (TRIM)")
        run("partprobe", disk.path); self.fact("Verfahren", ", ".join(done)); self.fact("Ende", time.strftime("%d.%m.%Y %H:%M"))
        self.add("Überschreiben", "good", "Jeder erreichbare Bereich wurde gelöscht"); self.add("Prüfung", "good", "Die ganze Festplatte ist leer" if self.thorough else "Alle geprüften Stellen sind leer")
        if ssd and not built_in: self.add("Reserve der SSD", "warning", "Ausgemusterte Speicherzellen sind von außen nicht erreichbar. Bei sehr sensiblen Daten zusätzlich zerstören.")
        if hidden and int(hidden[1]) < int(hidden[2]): self.add("Versteckter Bereich", "warning", f"{size((int(hidden[2]) - int(hidden[1])) * 512)} sind vom Hersteller oder Händler versteckt und wurden nicht gelöscht")
        self.finish("done", "Die Festplatte wurde gelöscht und geprüft.")
    def _command(self, disk):
        self.at(0, "Löschbefehl der SSD läuft"); code, _, _ = run("nvme", "format", disk.path, "--ses=1", "--force", timeout=1800); run("blockdev", "--rereadpt", disk.path); return code == 0
    def _empty(self, disk):
        raw = Raw(disk.path)
        try: return all(empty(raw.read(i * BLOCK, min(BLOCK, disk.bytes - i * BLOCK))) for i in spots(disk.bytes))
        except OSError: return False
        finally: raw.close()
    def _pace(self, begin, at, total, first, share):
        self.speed = at / max(1, time.monotonic() - begin); self.left = (total - at) / self.speed if self.speed > 1 else None; self.at(first + share * at / total)
    def _fill(self, disk, what, first, share):
        self.step = f"Festplatte wird mit {what} überschrieben"; raw, zero, begin, last, row_, lost = Raw(disk.path, True), bytes(BLOCK), time.monotonic(), 0, 0, 0
        try:
            for at in range(0, disk.bytes, BLOCK):
                self.check(); n = min(BLOCK, disk.bytes - at)
                try: raw.write(at, zero[:n] if what == "Nullen" else os.urandom(n)); row_ = 0
                except OSError:
                    lost += n; row_ += 1
                    if row_ >= 25: break
                if time.monotonic() - last > 1: last = time.monotonic(); self._pace(begin, at + n, disk.bytes, first, share)
            os.fsync(raw.fd)
        finally: raw.close()
        if lost: self.add("Überschreiben", "bad", "Teile der Festplatte ließen sich nicht überschreiben"); raise RuntimeError("Die Festplatte ist defekt und ließ sich nicht vollständig löschen. Bitte mechanisch zerstören, wenn darauf Kundendaten waren.")
    def _verify(self, disk):
        self.step = "Löschen wird geprüft"; places = range((disk.bytes + BLOCK - 1) // BLOCK) if self.thorough else spots(disk.bytes); raw, begin, last, total = Raw(disk.path), time.monotonic(), 0, len(places)
        try:
            for i, p in enumerate(places):
                self.check()
                try: clean = empty(raw.read(p * BLOCK, min(BLOCK, disk.bytes - p * BLOCK)))
                except OSError: clean = False
                if not clean: self.add("Prüfung", "bad", "Es wurden noch Daten gefunden"); raise RuntimeError("Nach dem Löschen sind noch Daten lesbar. Bitte noch einmal löschen oder die Festplatte zerstören.")
                if time.monotonic() - last > 1: last = time.monotonic(); self._pace(begin, (i + 1) * BLOCK, total * BLOCK, .8, .19)
        finally: raw.close()


# ---- looking for viruses

class VirusScan(Task):
    """Checks the files of a disk without starting it. Only reads; the names of the files stay on this screen."""
    kind, name = "virus", "Virenscan"
    PLACES = ["Users/*/Downloads", "Users/*/Desktop", "Users/*/Documents", "Users/*/AppData", "Users/*/Library/LaunchAgents", "ProgramData", "Windows/Temp", "Windows/System32/Tasks", "Library/LaunchAgents", "Library/LaunchDaemons", "Applications", "home/*"]
    def __init__(self, disk, everything, title, changed): super().__init__(title, changed, disk); self.everything, self.found = everything, []
    SUPPLY, LISTS = os.path.join(BOOT, "osstudio", "scanner"), "/var/lib/clamav"      # on the stick, put there by OS Studio
    @staticmethod
    def installed(): return shutil.which("clamscan") is not None
    @classmethod
    def ready(cls): return cls.installed() or bool(glob.glob(f"{cls.SUPPLY}/pakete/clamav*.zst"))
    @classmethod
    def list_date(cls):
        """Day the virus list was made, from its own header ("ClamAV-VDB:23 Dec 2026 06-28 +0000:..."), as time.struct_time or None."""
        found = []
        for path in glob.glob(f"{cls.LISTS}/daily.c*d"):
            with contextlib.suppress(OSError, ValueError, IndexError):
                with open(path, "rb") as f: day, month, year = f.read(64).decode("ascii", "replace").split(":")[1].split()[:3]
                found.append(time.struct_time((int(year), ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].index(month) + 1, int(day), 0, 0, 0, 0, 1, 0)))
        return max(found) if found else None
    def _work(self):
        self.about(self.disk); self._scanner(); disk = same_disk(self.disk); protect(disk); mounted, count, places = [], 0, []
        parts = [p for p in disk.readable_parts if p.fstype != "apfs"]
        if not parts: raise RuntimeError("Auf dieser Festplatte gibt es keinen Bereich, den der Virenscanner lesen kann. " + ("APFS vom Mac geht hier nicht." if any(p.fstype == "apfs" for p in disk.parts) else "Ist sie verschlüsselt, bitte zuerst unter „Festplatte retten“ mit dem Passwort öffnen."))
        try:
            for p in parts:
                root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
                if mount_source(p.fstype, p.path, root): mounted.append(root)
            if not mounted: raise RuntimeError("Das Dateisystem ist beschädigt und lässt sich nicht öffnen.")
            for root in mounted: places += [root] if self.everything else [x for y in self.PLACES for x in glob.glob(f"{root}/{y}")]
            places = places or mounted; self.at(0, "Dateien werden gezählt"); total = 0
            for x in places:
                for _, _, names in os.walk(x): self.check(); total += len(names)
            self.step = "Dateien werden geprüft"; last = 0
            def line(text):
                nonlocal count, last
                if text.endswith(" FOUND"): path, _, name = text[:-6].rpartition(": "); self.found.append((name, path)); count += 1
                elif ": " in text: count += 1
                if time.monotonic() - last > 1: last = time.monotonic(); self.step = f"{count} von {total} Dateien geprüft"; self.at(count / max(1, total))
            code, text = self._call(["clamscan", "-r", "--no-summary", "--cross-fs=no", "--max-filesize=100M", "--max-scansize=300M", *places], line=line)
            if code not in (0, 1) and not count: raise RuntimeError("Der Virenscanner ließ sich nicht starten. " + text.strip()[-300:])
        finally:
            for root in mounted: run("umount", root)
            close_locks(disk); forget()
        self.fact("Geprüft", f"{count} Dateien" + ("" if self.everything else " an typischen Orten")); names = sorted({n for n, _ in self.found})
        self.add("Viren", "bad" if self.found else "good", (f"{len(self.found)} Funde: " + ", ".join(names))[:300] if self.found else "Nichts gefunden")
        self.finish("done", ("1 verdächtige Datei gefunden." if len(self.found) == 1 else f"{len(self.found)} verdächtige Dateien gefunden.") if self.found else "Keine Viren gefunden.")
    def _scanner(self):
        """The scanner and its virus list are on the stick and get installed into memory. With internet the list is brought up to date."""
        m = re.search(r"MemTotal:\s+(\d+)", read_file("/proc/meminfo"))
        if m and int(m[1]) < 2_800_000: raise RuntimeError("Der Virenscanner braucht mindestens 3 GB Arbeitsspeicher.")
        packages = sorted(glob.glob(f"{self.SUPPLY}/pakete/*.zst")); lists = glob.glob(f"{self.SUPPLY}/liste/*"); connected = bool(online())
        if not self.installed() and packages: self.at(0, "Virenscanner wird vorbereitet"); self._call(["pacman", "-U", "--noconfirm", "--needed", *packages])
        if not self.installed():      # a stick from before, or the stick is no longer plugged in
            self.at(0, "Virenscanner wird geladen"); code, text = self._call(["pacman", "-Sy", "--noconfirm", "--needed", "clamav"])
            if code != 0 or not self.installed(): raise RuntimeError("Der Virenscanner ließ sich nicht laden. Bitte die Internetverbindung prüfen. " + text.strip()[-200:])
        os.makedirs(self.LISTS, exist_ok=True); run("chown", "clamav:clamav", self.LISTS)
        if not self.list_date():      # links save memory; an update replaces them by its own files
            for path in lists: link = os.path.join(self.LISTS, os.path.basename(path)); os.path.lexists(link) or os.symlink(path, link)
        text = ""
        if connected or not self.list_date():
            self.at(0, "Virenliste wird aktualisiert"); _, text = self._call(["timeout", "600", "freshclam", "--stdout"])
            if not self.list_date(): raise RuntimeError("Die Virenliste ließ sich nicht laden. " + text.strip()[-200:])
        made = self.list_date(); self.fact("Virenliste vom", time.strftime("%d.%m.%Y", made)); days = int((time.time() - time.mktime(made)) / 86400)
        if days > 30: self.add("Virenliste", "warning", f"{days} Tage alt, neuere Viren fehlen darin. Mit Internet wird sie aktuell.")


# ---- helping Windows to start

class Windows(Task):
    """First looks (read only) why Windows does not start, then repairs what was agreed to."""
    kind, name = "windows", "Windows-Hilfe"
    FIXES = {"sleep": "Hängenden Ruhezustand verwerfen (nicht gespeicherte Arbeit geht verloren)", "ntfs": "Dateisystem reparieren und von Windows beim nächsten Start prüfen lassen", "files": "Startdateien aus Windows neu kopieren", "entry": "Windows im Startmenü des Rechners eintragen", "mbr": "Startcode der Festplatte erneuern"}
    def __init__(self, disk, title, changed, fixes=()): super().__init__(title, changed, disk); self.fixes, self.offers = list(fixes), []
    def _work(self):
        self.about(self.disk)
        if self.fixes: self._repair()
        self.report["data"]["results"] = [x for x in self.report["data"]["results"] if x[0].startswith("Reparatur")]; self.at(.7, "Windows wird untersucht"); self._look()
        bad = [x for x in self.report["data"]["results"] if x[1] == "bad"]
        self.finish("done", ("Repariert. Bitte jetzt ohne Stick neu starten." if self.fixes else "Kein Startproblem gefunden.") if not bad else "Es bleibt etwas übrig, das hier nicht geht: " + bad[0][2] if self.fixes else ("1 Problem gefunden." if len(bad) == 1 else f"{len(bad)} Probleme gefunden."))
    def _find(self, disk):
        """(Windows partition, start partition or None)"""
        windows = start = None
        for p in disk.parts:
            if p.fstype not in ("ntfs", "vfat"): continue
            with self._open(p) as root:
                if not root: continue
                if p.fstype == "ntfs" and os.path.isdir(find_path(root, "Windows/System32") or ""): windows = p
                elif p.fstype == "vfat" and find_path(root, "EFI") or find_path(root, "Boot/BCD"): start = start or p
        if not windows and any(p.fstype == "BitLocker" for p in disk.parts): raise RuntimeError("Windows ist mit BitLocker verschlüsselt. Hier lässt es sich nicht reparieren, die Dateien kannst du mit dem Passwort retten.")
        if not windows: raise RuntimeError("Auf dieser Festplatte wurde kein Windows gefunden.")
        return windows, start
    @contextlib.contextmanager
    def _open(self, p, write=False):
        root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
        ok = run("mount", "-t", p.fstype if p.fstype == "vfat" else "ntfs-3g", "-o", "rw", p.path, root)[0] == 0 if write else mount_source(p.fstype, p.path, root)
        try: yield root if ok else None
        finally:
            if ok: run("umount", root, timeout=300)
    def _look(self):
        disk = same_disk(self.disk); self.fixes or protect(disk); level, text = health(disk); self.add("Festplatte", level, text); windows, start = self._find(disk); self.offers = offers = []
        flags = re.search(r"Volume Flags:\s*0x([0-9a-fA-F]+)", run("ntfsinfo", "-f", "-m", windows.path)[1]); mended = "ntfs" in self.fixes
        if not flags: self.add("Dateisystem", "unknown", "Zustand nicht lesbar")
        elif int(flags[1], 16) & 1: self.add("Dateisystem", "warning" if mended else "bad", "Windows prüft es beim nächsten Start selbst" if mended else "Nicht sauber geschlossen oder beschädigt"); offers += [] if mended else ["ntfs"]
        else: self.add("Dateisystem", "good", "Sauber")
        with self._open(windows) as root:
            if not root: raise RuntimeError("Das Windows-Dateisystem lässt sich nicht öffnen. Bitte zuerst die Daten retten.")
            missing = [n for n in ("Windows/System32/winload.efi", "Windows/System32/ntoskrnl.exe", "Windows/System32/config/SYSTEM", "Windows/System32/config/SOFTWARE") if not filled(find_path(root, n))]
            self.add("Windows-Dateien", "bad" if missing else "good", "Fehlt oder leer: " + ", ".join(x.rsplit("/", 1)[1] for x in missing) + ". Windows muss neu installiert werden." if missing else "Die wichtigsten Dateien sind da")
            if asleep(find_path(root, "hiberfil.sys")): self.add("Ruhezustand", "warning", "Windows wurde nicht ganz heruntergefahren. Bleibt es beim Start hängen, hilft Verwerfen."); offers.append("sleep")
            s = os.statvfs(root); free = s.f_bavail * s.f_frsize; self.add("Freier Platz", "good" if free > 3e9 else "warning", f"{size(free)} frei"); spare = filled(find_path(root, "Windows/Boot/EFI/bootmgfw.efi"))
        if not start: self.add("Startbereich", "bad", "Es gibt keinen Startbereich auf dieser Festplatte. Bitte mit einem Windows-Stick reparieren."); return
        with self._open(start) as root:
            if root and find_path(root, "EFI"):
                there = filled(find_path(root, "EFI/Microsoft/Boot/bootmgfw.efi")); menu = filled(find_path(root, "EFI/Microsoft/Boot/BCD"))
                self.add("Startdateien", "good" if there else "bad", "Vorhanden" if there else "Der Windows-Starter fehlt")
                if not there and spare: offers.append("files")
                self.add("Startkonfiguration", "good" if menu else "bad", "Vorhanden" if menu else "Fehlt. Das geht nur mit einem Windows-Stick (Befehl: bootrec /rebuildbcd).")
                if os.path.isdir(UEFI):
                    entry = "Windows Boot Manager" in run("efibootmgr")[1]; self.add("Eintrag im Rechner", "good" if entry else "bad", "Vorhanden" if entry else "Der Rechner kennt Windows nicht")
                    if not entry: offers.append("entry")
            elif root:
                self.add("Startdateien", "good" if find_path(root, "bootmgr") else "bad", "Vorhanden" if find_path(root, "bootmgr") else "bootmgr fehlt. Bitte mit einem Windows-Stick reparieren.")
                if "Windows 7" not in run("ms-sys", disk.path)[1]: self.add("Startcode", "warning", "Nicht der von Windows. Ist noch ein Linux auf der Festplatte, nicht ändern."); offers.append("mbr")
    def _repair(self):
        self.at(.05, "Reparatur wird vorbereitet"); disk = writable(self.disk); windows, start = self._find(disk); done = lambda what, ok, text="": self.add("Reparatur: " + self.FIXES[what].split(" (")[0], "good" if ok else "bad", text or ("Erledigt" if ok else "Hat nicht geklappt"))
        for i, what in enumerate(x for x in self.FIXES if x in self.fixes):
            self.check(); self.at(.1 + i * .12, self.FIXES[what])
            if what == "ntfs": done(what, run("ntfsfix", windows.path, timeout=600)[0] == 0)
            if what == "sleep":
                root = os.path.join(SOURCE_MOUNT, "windows"); os.makedirs(root, exist_ok=True); ok = run("mount", "-t", "ntfs-3g", "-o", "rw,remove_hiberfile", windows.path, root)[0] == 0; ok and run("umount", root, timeout=300); done(what, ok)
            if what == "files" and start:
                ok = False
                with self._open(windows) as a, self._open(start, True) as b:
                    if a and b:
                        new = find_path(a, "Windows/Boot/EFI/bootmgfw.efi"); efi = find_path(b, "EFI")
                        for folder, name in (("Microsoft/Boot", "bootmgfw.efi"), ("Boot", "bootx64.efi")):
                            place = find_path(efi, folder) or os.path.join(efi, folder); os.makedirs(place, exist_ok=True); old = find_path(place, name) or os.path.join(place, name)
                            if name == "bootx64.efi" and filled(old): continue       # may belong to another system
                            if os.path.exists(old): shutil.copyfile(old, old + ".alt")
                            shutil.copyfile(new, old)
                        ok = True
                done(what, ok)
            if what == "entry" and start: done(what, run("efibootmgr", "--create", "--disk", disk.path, "--part", re.search(r"(\d+)$", start.path)[1], "--label", "Windows Boot Manager", "--loader", "\\EFI\\Microsoft\\Boot\\bootmgfw.efi")[0] == 0)
            if what == "mbr": done(what, run("ms-sys", "-7", disk.path)[0] == 0)
        run("sync", timeout=300)


def find_path(root, path):
    """Like Windows, without regard to capitals; None if it does not exist."""
    for part in path.split("/"):
        try: root = next(os.path.join(root, x) for x in os.listdir(root) if x.casefold() == part.casefold())
        except (StopIteration, OSError): return None
    return root


def asleep(path):
    """Windows stopped in the middle: its memory lies in this file."""
    try:
        with open(path or "", "rb") as f: return f.read(4).lower() == b"hibr"
    except OSError: return False


def filled(path): return bool(path and os.path.isfile(path) and os.path.getsize(path) > 0)


# ---- resetting a local Windows password

WIN_SAM = "Windows/System32/config/SAM"


def windows_ntfs(disk):
    """(partition with the Windows accounts, None) or (None, reason). Reads only."""
    for p in disk.parts:
        if p.fstype != "ntfs": continue
        root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
        if not mount_source("ntfs", p.path, root): continue
        try: has = bool(find_path(root, WIN_SAM))
        finally: run("umount", root, timeout=300)
        if has: return p, None
    if any(p.fstype == "BitLocker" for p in disk.parts): return None, "Windows ist mit BitLocker verschlüsselt. Ein Passwort lässt sich hier nicht zurücksetzen."
    return None, "Auf dieser Festplatte wurde kein Windows gefunden."


def windows_accounts(disk):
    """(partition path, [{name, admin, disabled}]) of the local Windows accounts. Reads only. Microsoft- und Domänen-Konten stehen hier nicht oder lassen sich so nicht öffnen."""
    disk = same_disk(disk); p, why = windows_ntfs(disk)
    if why: raise RuntimeError(why)
    root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
    if not mount_source("ntfs", p.path, root): raise RuntimeError("Das Windows-Dateisystem lässt sich nicht lesen.")
    try:
        out = run("chntpw", "-l", find_path(root, WIN_SAM), timeout=60)[1]; users = []
        for line in out.splitlines():
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) >= 4 and re.fullmatch(r"[0-9a-fA-F]{4}", cells[0]) and cells[1]:
                users.append(dict(name=cells[1], admin="ADMIN" in cells[2], disabled="dis" in cells[3] or "lock" in cells[3]))
        return p.path, users
    finally: run("umount", root, timeout=300)


class Password(Task):
    """Leert das Passwort eines lokalen Windows-Kontos, damit der Kunde sich wieder anmelden kann. Nur mit seinem Einverständnis. Die Kontendatei wird vorher gesichert, der Kontoname kommt nicht in den Bericht."""
    kind, name = "password", "Windows-Passwort"
    def __init__(self, disk, part_path, user, title, changed): super().__init__(title, changed, disk); self.part_path, self.user = part_path, user
    def _work(self):
        self.about(self.disk); self.at(.1, "Windows wird vorbereitet"); disk = writable(self.disk)
        p = next((x for x in disk.parts if x.path == self.part_path and x.fstype == "ntfs"), None)
        if not p:
            p, why = windows_ntfs(disk)
            if why: raise RuntimeError(why)
        root = os.path.join(SOURCE_MOUNT, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
        self.at(.3, "Kontendatei wird geöffnet")
        if run("mount", "-t", "ntfs-3g", "-o", "rw", p.path, root)[0] != 0:
            raise RuntimeError(ASLEEP + " Oder das Dateisystem ist beschädigt – dann hilft zuerst „Windows-Hilfe“.")
        try:
            sam = find_path(root, WIN_SAM)
            if not sam: raise RuntimeError("Die Kontendatei von Windows wurde nicht gefunden.")
            shutil.copyfile(sam, sam + ".osstudio-" + time.strftime("%Y%m%d%H%M")); self.at(.6, "Passwort wird zurückgesetzt")
            code, out = run("chntpw", "-u", self.user, sam, timeout=120, data="1\nq\ny\n"); ok = code == 0 and re.search(r"cleared|blank|written|hive", out, re.I)
            self.fact("Einverständnis des Kunden", "Ja, lag vor"); self.fact("Konto", "Ein lokales Windows-Konto")
            self.add("Passwort", "good" if ok else "bad", "Zurückgesetzt. Beim nächsten Start ohne Passwort anmelden und sofort ein neues vergeben." if ok else "Ließ sich nicht zurücksetzen – vermutlich ein Microsoft-Konto. Das geht nur online über account.microsoft.com.")
            run("sync", timeout=120)
            self.finish("done" if ok else "failed", "Erledigt. Jetzt ohne Stick neu starten und ohne Passwort anmelden." if ok else "Nicht möglich. Bei einem Microsoft-Konto hilft nur das Zurücksetzen über das Microsoft-Konto im Internet.")
        finally: run("umount", root, timeout=300)


# ---- long test under load

class Stress(Task):
    """Processor, memory and cooling for up to a night. If the computer breaks down meanwhile, the note on the stick tells it after the next start."""
    kind, name = "stress", "Belastungstest"
    ROUND, NOTE = 300, 120                                   # seconds per phase and between two notes on the stick
    PHASES = [("Prozessor", ["--cpu", "0", "--cpu-method", "all"], False), ("Arbeitsspeicher", ["--vm-method", "all"], True), ("Alles zusammen", ["--cpu", "0", "--vm-method", "all"], True)]
    def __init__(self, title, changed, facts, seconds, note=lambda report: None):
        super().__init__(title, changed); self.seconds, self.note = seconds, note; self.report["data"]["facts"] = facts
        self.warm, self.begin, self.noted = [], 0, 0         # [(seconds since the start, °C)]
    def _work(self):
        self.begin = time.monotonic(); slow, wrong = throttled(), hardware_errors(); faults, rounds, tested = {}, 0, set(); self._note()
        while self.passed() < self.seconds - 5:
            name, what, memory = self.PHASES[rounds % len(self.PHASES)]; rounds += 1; self.step = f"{name} · Runde {(rounds - 1) // len(self.PHASES) + 1}"
            seconds = max(5, int(min(self.ROUND, self.seconds / len(self.PHASES), self.seconds - self.passed())))
            if memory:
                m = re.search(r"MemAvailable:\s+(\d+)", read_file("/proc/meminfo")); free = int(m[1]) // 1024 if m else 1024; workers = min(4, os.cpu_count() or 1)
                what = what + ["--vm", str(workers), "--vm-bytes", f"{max(64, free * 6 // 10 // workers)}M"]
            code, text = self._call(["stress-ng", *what, "--verify", "--timeout", f"{seconds}s"], self._watch)
            if code == 2 or re.search(r"\bfail:", text): faults.setdefault(name, []).append(self.passed())
            elif code == 0: tested.add(name)
            elif rounds >= len(self.PHASES) and not tested and not faults: raise RuntimeError("Der Belastungstest ließ sich auf diesem Rechner nicht starten. " + text.strip()[-200:])
        self.fact("Dauer", span(self.passed()))
        for name, _, _ in self.PHASES:
            if name in faults: self.add(name, "bad", f"{len(faults[name])} × Fehler, zuerst nach {span(faults[name][0])}" + (". Speicherriegel einzeln prüfen." if name == "Arbeitsspeicher" else ""))
            else: self.add(name, "good" if name in tested else "unknown", "Ohne Fehler" if name in tested else "Test war hier nicht möglich")
        self._warmth(throttled() - slow); more = hardware_errors() > wrong
        self.add("Hardware-Meldungen", "bad" if more else "good", "Der Rechner hat selbst Hardwarefehler gemeldet" if more else "Keine")
        levels = [x[1] for x in self.report["data"]["results"]]
        self.finish("done", "Unter Last sind Fehler aufgetreten." if "bad" in levels else "Durchgehalten, aber es gibt Auffälligkeiten." if "warning" in levels else f"{span(self.passed())} ohne Fehler durchgehalten.")
    def passed(self): return time.monotonic() - self.begin
    def _warmth(self, slow):
        hot = [t for _, t in self.warm]
        if not hot: self.add("Temperatur", "unknown", "Kein Temperaturfühler lesbar"); return
        self.add("Temperatur", "warning" if max(hot) >= 95 else "good", f"Höchstens {max(hot)} °C, im Schnitt {round(sum(hot) / len(hot))} °C" + (" · Prozessor hat sich wegen Hitze gebremst" if slow > 0 else "") + (". Lüfter und Wärmeleitpaste prüfen." if max(hot) >= 95 else ""))
    def _watch(self):
        now, hot = self.passed(), temperature()
        if hot and (not self.warm or now - self.warm[-1][0] >= max(1, self.seconds / 2000)): self.warm.append((now, hot))
        self.left = max(0, self.seconds - now); self.at(now / self.seconds)
        if now - self.noted >= self.NOTE: self._note()
        left = charge()
        if left is not None and left <= 8 and not plugged_in(): raise RuntimeError("Der Akku ist fast leer. Bitte das Netzteil anschließen und neu starten.")
    def _note(self):
        self.noted = self.passed(); r = json.loads(json.dumps(self.report)); r["seconds"], r["warm"] = int(self.noted), self.warm[-1][1] if self.warm else 0
        self.note(r)
    def finish(self, state, message):
        self.note(dict(self.report, state=state, message=message[:1000])); super().finish(state, message)      # first the stick: from now on it is no breakdown any more
    def stopped(self): return f"Nach {span(self.passed())} abgebrochen, bis dahin lief der Rechner."


def span(seconds):
    m = int(seconds) // 60
    return f"{int(seconds)} Sekunden" if m < 2 else f"{m} Minuten" if m < 120 else f"{m // 60} Std." + (f" {m % 60} Min." if m % 60 else "")


def broke_down(report):
    """A note of a load test that never ended: the computer went off or restarted in the middle of it."""
    r = dict(report); seconds, warm = r.pop("seconds", 0), r.pop("warm", 0); data = r.get("data") or {}
    text = f"Der Rechner ist während des Tests abgestürzt oder ausgegangen, nach {'mindestens ' + span(seconds) if seconds >= 60 else 'wenigen Minuten'}."
    r.update(state="failed", message=text, data=dict(facts=data.get("facts") or [], results=(data.get("results") or []) + [["Absturz", "bad", text + (f" Zuletzt gemessen: {warm} °C." if warm else "")]])); return r


def throttled():
    """How often the processor slowed itself down because of heat."""
    return sum(int(x) for x in (read_file(p) for p in glob.glob("/sys/devices/system/cpu/cpu*/thermal_throttle/*_throttle_count")) if x.isdigit())


def hardware_errors():
    """Errors the hardware itself reported since the start of the system."""
    return run("dmesg")[1].count("[Hardware Error]") + sum(int(x) for x in (read_file(p) for p in glob.glob("/sys/devices/system/edac/mc/mc*/[cu]e_count")) if x.isdigit())


def plugged_in(root="/sys/class/power_supply"):
    states = [read_file(p + "/online") for p in glob.glob(root + "/*") if read_file(p + "/type") in ("Mains", "USB")]
    return not states or "1" in states


# ---- putting rescued files onto the new computer

CLOUDS = ["", "OneDrive*/", "Library/Mobile Documents/com~apple~CloudDocs/"]
NEW_NAMES = {"desktop": "Desktop", "documents": "Documents", "pictures": "Pictures", "movies": "Videos", "music": "Music", "downloads": "Downloads"}
REST = "rest"
NOBODY = {"public", "default", "default user", "all users", "defaultuser0", "shared", "guest", "lost+found", "öffentlich", "deleted users"}
HIDDEN = {"appdata", "library", "application data", "anwendungsdaten", "local settings", "lokale einstellungen", "cookies", "nethood", "printhood", "recent", "sendto", "templates", "vorlagen", "start menu", "startmenü", "netzwerkumgebung", "druckumgebung", "snap", "intelgraphicsprofiles", "microsoftedgebackups"}      # belong to the old system
SYSTEM = {"windows", "windows.old", "program files", "program files (x86)", "programme", "programdata", "system volume information", "recovery", "perflogs", "msocache", "config.msi", "documents and settings", "dokumente und einstellungen", "users", "home", "system", "applications", "private", "cores", "network", "volumes", "opt",
           "bin", "boot", "dev", "etc", "lib", "lib32", "lib64", "libx32", "media", "mnt", "proc", "root", "run", "sbin", "srv", "sys", "tmp", "usr", "var", "lost+found", "intel", "amd", "drivers", "@", "@home", "@snapshots", "efi"}
JUNK = re.compile(r"desktop\.ini|thumbs\.db|\.ds_store|\._.*|\.localized|ntuser\..*|pagefile\.sys|swapfile\.sys|hiberfil\.sys|dumpstack\.log.*|bootmgr|bootnxt|ntldr|ntdetect\.com|boot\.ini|swap\.img|swapfile|usrclass\.dat.*", re.I)


def people(root):
    """[(name, folder)] of everyone with own files in a file system; nobody means the whole of it."""
    found = []
    for top in ("Users", "home", "Documents and Settings", "Dokumente und Einstellungen"):
        place = find_path(root, top)
        if place and not os.path.islink(place): found += [(n, f"{os.path.basename(place)}/{n}") for n in sorted(folders_in(place)(""), key=str.casefold) if n.casefold() not in NOBODY and not n.startswith((".", "$"))]
    return found


def groups_of(home):
    """{group: its folders} inside one home."""
    names = folders_in(home); return {k: f for k, f in ((k, group_folders(names, {k}, CLOUDS)) for k, _, _ in GROUPS) if f}


def rest_of(home, top):
    """What else is worth taking along: everything but the known folders, programs and the old system. top: the whole file system instead of one home."""
    known = {x for f in groups_of(home).values() for x in f}; found = []
    with os.scandir(home) as entries: names = [x for x in entries if not x.name.startswith((".", "$")) and not x.is_symlink() and not JUNK.fullmatch(x.name)]
    system = top and {x.name.casefold() for x in names} & {"users", "home", "windows", "documents and settings", "dokumente und einstellungen"}
    return sorted(x.path for x in names if x.name not in known and x.name.casefold() not in (SYSTEM if system else {"system volume information", "lost+found"} if top else HIDDEN))


@contextlib.contextmanager
def rescued(folder):
    """[(name, place)] with the files of one rescue. A disk image is opened for reading as well."""
    files = os.path.join(folder, "Dateien"); image = os.path.join(folder, IMAGE); loop, mounted, found, kinds, trouble = "", [], [], set(), ""
    try:
        if os.path.exists(image):
            code, out, err = run("losetup", "--read-only", "--find", "--partscan", "--show", image); loop = out.strip() if code == 0 else ""
            if not loop: trouble = "Das Abbild der Festplatte lässt sich nicht öffnen. " + err.strip()[-200:]
            run("udevadm", "settle", timeout=20)
            for path in (sorted(glob.glob(loop + "p*")) or [loop]) if loop else ():
                kind = run("blkid", "-p", "-o", "value", "-s", "TYPE", path)[1].strip(); kinds.add(kind)
                if kind not in READABLE or kind == "apfs": continue
                place = os.path.join(SOURCE_MOUNT, "zurueck-" + os.path.basename(path)); os.makedirs(place, exist_ok=True)
                if not mount_source(kind, path, place): continue
                mounted.append(place); names = [n for n in folders_in(place)("") if not n.startswith((".", "$"))]
                if {n.casefold() for n in names} - {"efi", "boot", "system volume information", "lost+found", "recovery", "grub", "loader"}: found.append((run("blkid", "-p", "-o", "value", "-s", "LABEL", path)[1].strip(), place))
            if "apfs" in kinds: trouble = "Das ist das Abbild einer Mac-Festplatte (APFS). Es lässt sich nur am Mac öffnen."
            elif kinds & CLOSED: trouble = "Das Abbild ist verschlüsselt. Bitte die Festplatte noch einmal retten und dabei das Passwort eingeben."
        if not found and os.path.isdir(files):                   # taken out of an encrypted image: without a folder for the volume
            found = [("", files)] if kinds & CLOSED else [(n, os.path.join(files, n)) for n in sorted(folders_in(files)(""))]
        single = os.path.join(folder, "Einzelne Dateien")
        if os.path.isdir(single): found.append(("Einzelne Dateien", single))
        if not found: raise RuntimeError(trouble or "In dieser Rettung wurden keine Dateien gefunden.")
        yield found
    finally:
        for place in mounted: run("umount", place)
        if loop: run("losetup", "--detach", loop)


def _with_rescue(part, key, use):
    """use(folder of the rescue) with its drive opened for reading."""
    def look(t):
        folder = next((f for f, r in saved_reports(t.root) if r["key"] == key), None)
        if not folder: raise RuntimeError("Diese Rettung ist nicht mehr auf der Festplatte.")
        return use(folder)
    done = []; _look_inside(part, lambda t: done.append(look(t)))
    if not done: raise RuntimeError("Die Festplatte mit den geretteten Daten lässt sich nicht öffnen. Bitte neu anschließen.")
    return done[0]


def owners(part, key):
    """Whose files are in a rescue: [{id, name, groups, rest}]. For the screen only, the names go nowhere else."""
    def use(folder):
        with rescued(folder) as volumes:
            found = []
            for volume, place in volumes:
                here = people(place)
                for name, home in here: found.append(dict(id=f"{volume}/{home}", name=name, groups=list(groups_of(os.path.join(place, home))), rest=bool(rest_of(os.path.join(place, home), False))))
                groups, rest = list(groups_of(place)), bool(rest_of(place, True))
                if groups or rest: found.append(dict(id=f"{volume}/", name="Andere Ordner" if here else volume or "Alle Dateien", groups=groups, rest=rest))
            return found
    return _with_rescue(part, key, use)


HOME_SYSTEMS = ("ntfs", "ext4", "btrfs", "xfs")
NEW = "/mnt/osstudio-neu"
ASLEEP = "Windows wurde nicht ganz heruntergefahren. Bitte Windows starten, beim Klick auf „Herunterfahren“ die Umschalttaste gedrückt halten und es dann noch einmal versuchen."


def new_homes(disk):
    """People on the new computer: [{part, home, name, system}]"""
    found = []
    for p in disk.parts:
        if p.fstype not in HOME_SYSTEMS or p.bytes < 2_000_000_000: continue
        root = os.path.join(NEW, os.path.basename(p.path)); os.makedirs(root, exist_ok=True)
        if not mount_source(p.fstype, p.path, root): continue
        try:
            if p.fstype == "ntfs": found += [dict(part=p.path, home=h, name=n, system="Windows") for n, h in people(root) if find_path(root, h + "/NTUSER.DAT")]
            else: found += [dict(part=p.path, home=h, name=n, system="Linux") for n, h in people(root)]
        finally: run("umount", root)
    return found


def read_rights(path):
    """Rights of a file on NTFS. os.getxattr starts with room for 128 bytes, and ntfs-3g answers that with an error instead of asking for more."""
    room = ctypes.create_string_buffer(65536); n = ctypes.CDLL(None, use_errno=True).getxattr(os.fsencode(path), b"system.ntfs_acl", room, ctypes.c_size_t(len(room)))
    return room.raw[:n] if n > 0 else b""


def windows_rights(home):
    """(rights for new folders, for new files) below a home, from the rights of the home itself, like Windows hands them down. None if they are not readable."""
    try:
        control, owner, _, _, acl = struct.unpack_from("<HIIII", home, 2); revision, _, _, count, _ = struct.unpack_from("<BBHHH", home, acl); at = acl + 8; folder, file, person = [], [], b""
        if not acl or not control & 4: return None
        sid = lambda place: home[place:place + 8 + 4 * home[place + 1]]
        for _ in range(count):
            kind, flags, length = struct.unpack_from("<BBH", home, at); rest = home[at + 4:at + length]; at += length; who = rest[4:]
            if kind == 0 and not person and (who[:2] == b"\x01\x05" and who[7:12] == b"\x05\x15\0\0\0" or who[7:12] == b"\x0c\x01\0\0\0"): person = who      # the account itself, not a group of the system
            if not flags & 3: continue
            deeper = 0 if flags & 4 else flags & 3
            if flags & 2 or deeper: folder.append(struct.pack("<BBH", kind, 0x10 | deeper | (0 if flags & 2 else 8), length) + rest)
            if flags & 1: file.append(struct.pack("<BBH", kind, 0x10, length) + rest)
        person = person or sid(owner)
        def built(aces): body = b"".join(aces); return struct.pack("<BBHIIII", 1, 0, 0x8404, 20, 20 + len(person), 0, 20 + 2 * len(person)) + person * 2 + struct.pack("<BBHHH", revision, 0, 8 + len(body), len(aces), 0) + body
        return (built(folder), built(file)) if folder and file else None
    except (struct.error, IndexError): return None


class Restore(Task):
    """Rescued files → the folders of someone on the new computer. Nothing that is there already gets replaced or deleted."""
    kind, name = "restore", "Daten zurückspielen"
    def __init__(self, source, key, disk, place, wanted, groups, title, changed):
        """source: partition with the rescue, key: which one, place: one of new_homes(disk), wanted: ids from owners()"""
        super().__init__(title, changed, disk); self.source, self.key, self.place, self.wanted, self.groups = source, key, place, set(wanted), list(groups)
        self.total = self.done = 0; self.tick = 0.0; self.lost = []      # lost: only for this screen
    @staticmethod
    def problem(disk, source):
        """Why files cannot be put onto this disk, or None."""
        kinds = {p.fstype for p in disk.parts}
        if disk.path == source.disk.path: return "Hier liegen die geretteten Daten"
        if any(p.label.startswith("RESCUE") for p in disk.parts): return "Das ist der Rettungs-Stick"
        if kinds & set(HOME_SYSTEMS) or kinds & {"BitLocker", "crypto_LUKS"}: return None
        return "Mac-Festplatten lassen sich hier nicht beschreiben" if kinds & {"apfs", "hfsplus", "CoreStorage"} else "Kein Windows oder Linux gefunden"
    def stopped(self): return "Abgebrochen. Was schon kopiert ist, bleibt auf dem neuen Rechner. Beim nächsten Mal geht es dort weiter."
    def _work(self):
        self.about(self.disk); self.at(0, "Neue Festplatte wird vorbereitet")
        if self.problem(self.disk, self.source): raise RuntimeError(self.problem(self.disk, self.source) + ".")
        try:
            disk = writable(self.disk)
            for p in disk.parts:
                if p.fstype in LOCKS and SECRETS: any(_open_lock(p.fstype, p.path, OPEN + os.path.basename(p.path), x, write=True)[0] == 0 for x in SECRETS)
            disk = same_disk(self.disk); part = next((p for p in disk.parts if p.path == self.place["part"]), None)
            if not part: raise RuntimeError("Der gewählte Bereich ist nicht mehr da. Bitte neu auswählen.")
            with self._opened(part) as root:
                home = os.path.join(root, self.place["home"])
                if not os.path.isdir(home): raise RuntimeError("Der gewählte Benutzer ist nicht mehr da. Bitte neu auswählen.")
                _with_rescue(self.source, self.key, lambda folder: self._copy(folder, root, home)); self.step = "Alles wird fertig geschrieben"; self.changed(self); run("sync", "-f", root, timeout=1800); self.fact("Kopiert", size(self.total))
        finally: close_locks(self.disk); forget()
        bad = len(self.lost); self.finish("done", "Alles ist auf dem neuen Rechner." if not bad else ("1 Datei ließ" if bad == 1 else f"{bad} Dateien ließen") + " sich nicht kopieren, der Rest ist auf dem neuen Rechner.")
    @contextlib.contextmanager
    def _opened(self, part):
        root = os.path.join(NEW, os.path.basename(part.path)); os.makedirs(root, exist_ok=True)
        if part.fstype == "ntfs":
            with contextlib.ExitStack() as stack:
                if mount_source("ntfs", part.path, root):
                    stack.callback(run, "umount", root)
                    if asleep(find_path(root, "hiberfil.sys")): raise RuntimeError(ASLEEP)
            run("blockdev", "--setrw", part.path)
        code, _, err = run("mount", "-t", "ntfs-3g", "-o", "rw,permissions", part.path, root) if part.fstype == "ntfs" else run("mount", "-t", part.fstype, "-o", "rw", part.path, root)
        if code != 0: raise RuntimeError("Die neue Festplatte lässt sich nicht beschreiben. " + err.strip()[-300:])
        try:
            probe = os.path.join(root, ".osstudio-test")
            try:
                with open(probe, "w") as f: f.write("x")
                os.remove(probe)
            except OSError: raise RuntimeError(ASLEEP if part.fstype == "ntfs" else "Die neue Festplatte ist schreibgeschützt.") from None
            yield root
        finally:
            if run("umount", root, timeout=1800)[0] != 0: time.sleep(3); run("umount", root, timeout=600)
    def _copy(self, folder, root, home):
        names = {k: n for k, n, _ in GROUPS}; names[REST] = "Übrige Dateien"; mine = os.stat(home); self.owner = (mine.st_uid, mine.st_gid) if self.place["system"] == "Linux" else None; self.rights = None
        if self.place["system"] == "Windows" and hasattr(os, "setxattr"): self.rights = windows_rights(read_rights(home))
        with rescued(folder) as volumes:
            jobs = []                                                     # (group, from, to, folders to leave out)
            for volume, place in volumes:
                for _, sub in people(place) + [("", "")]:
                    if f"{volume}/{sub}" not in self.wanted: continue
                    old = os.path.join(place, sub).rstrip("/"); there = groups_of(old); chosen_ = {k: f for k, f in there.items() if k in self.groups}
                    taken = {os.path.join(old, x) for f in chosen_.values() for x in f}
                    for k, found in chosen_.items(): jobs += [(k, os.path.join(old, x), self._goal(home, k), taken - {os.path.join(old, x)}) for x in found]
                    if REST in self.groups:
                        goal = self._free(os.path.join(self._goal(home, "documents"), "Gerettete Daten")); known = {os.path.join(old, x) for f in there.values() for x in f}
                        jobs += [(REST, x, goal, known) for x in rest_of(old, not sub)]
            if not jobs: raise RuntimeError("Von der Auswahl ist in dieser Rettung nichts vorhanden.")
            self.at(0, "Größe wird ermittelt"); self.total = sum(self._weigh(a, leave) for _, a, _, leave in jobs); s = os.statvfs(root); free = s.f_bavail * s.f_frsize
            if free < self.total + 1_000_000_000: raise RuntimeError(f"Auf dem neuen Rechner sind nur {size(free)} frei, gebraucht werden {size(self.total)}. Bitte weniger auswählen.")
            self.begin = time.monotonic()
            for k in [k for k in [*names] if any(j[0] == k for j in jobs)]:
                self.count = dict(new=0, same=0, twice=0, lost=0); self.step = f"Kopiert wird: {names[k]}"; self.changed(self)
                for _, a, b, leave in (j for j in jobs if j[0] == k):
                    if os.path.isdir(a) and k != REST: self._tree(a, self._folder(b), leave)
                    else: self._entry(a, self._folder(b), leave)
                c = self.count; text = [f"{c['new']} Datei{'' if c['new'] == 1 else 'en'} kopiert"] + ([f"{c['same']} schon vorhanden"] if c["same"] else []) + ([f"{c['twice']} mit neuem Namen, weil es den Namen schon gab"] if c["twice"] else []) + ([f"{c['lost']} nicht lesbar"] if c["lost"] else [])
                self.add(names[k], "warning" if c["lost"] else "good", " · ".join(text))
    def _goal(self, home, group):
        """The folder of a group on the new computer, whatever it is called there."""
        if group == "mail": return self._free(os.path.join(self._goal(home, "documents"), "Gerettete E-Mails"))
        for x in groups_of(home).get(group) or []:
            if "/" not in x or x.startswith("OneDrive"): return os.path.join(home, x)
        return self._free(os.path.join(home, NEW_NAMES[group]))
    @staticmethod
    def _free(path):
        """Another name if there is a file or a link that leads somewhere else."""
        return path if os.path.isdir(path) and not os.path.islink(path) or not os.path.lexists(path) else path + " (gerettet)"
    def _weigh(self, path, leave):
        if not os.path.isdir(path): return os.lstat(path).st_size
        total = 0
        for d, folders, names in os.walk(path):
            self.check(); folders[:] = [x for x in folders if os.path.join(d, x) not in leave]
            for n in names:
                with contextlib.suppress(OSError): total += os.lstat(os.path.join(d, n)).st_size
        return total
    def _folder(self, path):
        if not os.path.isdir(path):
            parent = os.path.dirname(path)
            if not os.path.isdir(parent): self._folder(parent)
            os.mkdir(path); self._own(path)
        return path
    def _own(self, path):
        """New files belong to the person they are for, not to everybody."""
        if self.owner: os.chown(path, *self.owner, follow_symlinks=False)
        if self.rights: os.setxattr(path, "system.ntfs_acl", self.rights[0 if os.path.isdir(path) else 1])
    def _tree(self, a, b, leave=()):
        self.check()
        try:
            with os.scandir(a) as found: entries = sorted((x.path for x in found), key=str.casefold)
        except OSError: self._gone(a); return
        here = {x.casefold(): x for x in os.listdir(b)}
        for path in entries: self._entry(path, b, leave, here)
    def _entry(self, a, folder, leave=(), here=None):
        """One file or folder into `folder`. Names are compared like Windows does it, without regard to capitals."""
        name = os.path.basename(a)
        if a in leave or JUNK.fullmatch(name) or os.path.islink(a): return
        if here is None: here = {x.casefold(): x for x in os.listdir(folder)}
        name = safe_name(name); stem, end = os.path.splitext(name); is_folder = os.path.isdir(a)
        if is_folder: stem, end = name, ""
        elif not os.path.isfile(a): return
        try: old = None if is_folder else os.stat(a)
        except OSError: self._gone(a); return
        n = 0
        while True:
            new = name if not n else f"{stem} (gerettet{'' if n == 1 else f' {n}'}){end}"; there = here.get(new.casefold()); path = os.path.join(folder, there or new)
            if not there: break
            if is_folder and os.path.isdir(path) and not os.path.islink(path): self._tree(a, path, leave); return
            if not is_folder and os.path.isfile(path) and not os.path.islink(path):
                if os.path.getsize(path) == old.st_size and self._equal(a, path): self.count["same"] += 1; self._moved(old.st_size); return
            n += 1
        here[new.casefold()] = new
        if is_folder: self._folder(path); self._tree(a, path, leave); return
        part = os.path.join(folder, ".osstudio-teil"); reading = True
        try:
            with open(a, "rb") as f, open(part, "wb") as g:
                while True:
                    self.check(); reading = True; data = f.read(BLOCK)
                    if not data: break
                    reading = False; g.write(data); self._moved(len(data))
                reading = False
            if os.path.getsize(part) != old.st_size: raise OSError(5, "unvollständig")
            self._own(part); os.utime(part, (old.st_mtime, old.st_mtime)); os.rename(part, path); self.count["new"] += 1; self.count["twice"] += bool(n)
        except OSError as e:
            with contextlib.suppress(OSError): os.remove(part)
            if e.errno == 28: raise RuntimeError("Die neue Festplatte ist voll.") from None
            if not os.path.exists(self.source.path): raise RuntimeError("Die Festplatte mit den geretteten Daten wurde getrennt. Bitte wieder anschließen und noch einmal starten.") from None
            if not os.path.exists(self.place["part"]) or not reading and e.errno in (5, 30): raise RuntimeError("Auf die neue Festplatte lässt sich nicht mehr schreiben. Bitte ihren Zustand prüfen.") from None
            self._gone(a)
        except Stopped:
            with contextlib.suppress(OSError): os.remove(part)
            raise
    def _equal(self, a, b):
        try:
            with open(a, "rb") as f, open(b, "rb") as g:
                while True:
                    self.check(); x = f.read(BLOCK)
                    if x != g.read(BLOCK): return False
                    if not x: return True
        except OSError: return False
    def _gone(self, path): self.count["lost"] += 1; self.lost.append(os.path.relpath(path, SOURCE_MOUNT if path.startswith(SOURCE_MOUNT) else TARGET_MOUNT))
    def _moved(self, length):
        self.done += length; now = time.monotonic()
        if now - self.tick > .5: self.tick = now; self.speed = self.done / max(1, now - self.begin); self.left = (self.total - self.done) / max(1, self.speed); self.at(self.done / max(1, self.total))


# ---- reports that could not be sent yet stay on the stick

@contextlib.contextmanager
def writable_stick(boot=BOOT):
    """The osstudio folder of the stick, writable for a moment; None if that is not possible."""
    stick = os.path.join(boot, "osstudio"); ok = os.path.isdir(stick) and run("mount", "-o", "remount,rw", boot)[0] == 0
    try: yield stick if ok else None
    finally:
        if ok: run("sync", "-f", boot); run("mount", "-o", "remount,ro", boot)


# ---- the stick keeps itself up to date over the internet, instead of being made anew

VERSION = "1.28.0"                                              # the program version on this stick
PROGRAM_FILES = ("rettung.py", "rettung_core.py", "start.sh", "osstudio.yaml", "logo.png", "start.png", "autorun")      # files an update may replace; nothing outside osstudio/, no system files


def version_newer(a, b):
    def parts(v): return [int(x) for x in re.findall(r"\d+", v or "")]
    return parts(a) > parts(b)


def update_checksum(files):
    """One checksum over all files, so a half-downloaded or tampered update is refused."""
    h = hashlib.sha256()
    for name in sorted(files): h.update(name.encode()); h.update(b"\0"); h.update(base64.b64decode(files[name]))
    return h.hexdigest()


def program_update(call, version=VERSION):
    """The newest program update on the server that is newer than this stick, or None. `call(method, path)` like the reporter's; only a logged-in stick may read it."""
    items = call("GET", "/api/collections/rescue_update/records?" + urllib.parse.urlencode({"sort": "-created", "perPage": 1}))["items"]
    if not items: return None
    record = items[0]
    return record if version_newer(record.get("version", ""), version) else None


def apply_program_update(record, boot=BOOT):
    """Checks the downloaded update and writes it onto the stick. The computer has to be restarted afterwards; only then is the new version used. Returns the new version or raises; on any doubt nothing is changed."""
    files = record.get("files")
    if not isinstance(files, dict) or not files.get("rettung.py") or not files.get("rettung_core.py"): raise RuntimeError("Das Update ist unvollständig. Es wurde nichts verändert.")
    if update_checksum(files) != record.get("sha256"): raise RuntimeError("Das Update ist beschädigt (die Prüfsumme stimmt nicht). Es wurde nichts verändert.")
    decoded = {}
    for name, blob in files.items():
        if name not in PROGRAM_FILES: raise RuntimeError(f"Das Update enthält eine unerwartete Datei ({name}). Es wurde nichts verändert.")
        try: decoded[name] = base64.b64decode(blob, validate=True)
        except (ValueError, TypeError): raise RuntimeError("Das Update ist beschädigt. Es wurde nichts verändert.")
    with writable_stick(boot) as stick:
        if not stick: raise RuntimeError("Der Stick ist schreibgeschützt, das Update lässt sich nicht speichern.")
        for name, data in decoded.items():
            tmp = os.path.join(stick, name + ".neu")
            with open(tmp, "wb") as f: f.write(data); f.flush(); os.fsync(f.fileno())
            os.replace(tmp, os.path.join(stick, name))          # each file in one step; a power cut never leaves half a file
    return record.get("version", "")

def keep_report(report, boot=BOOT):
    with writable_stick(boot) as stick:
        if not stick: return False
        try: os.makedirs(stick + "/berichte", exist_ok=True); write_json(f"{stick}/berichte/{report['key']}.json", report); return True
        except OSError: return False

def kept_reports(boot=BOOT):
    found = []
    for path in glob.glob(boot + "/osstudio/berichte/*.json"):
        try:
            with open(path, encoding="utf-8") as f: r = json.load(f)
            if r.get("table") == "rescue_checks" and r.get("key"): found.append(dict(broke_down(r), news=True) if r.get("state") == "running" else r)
        except (OSError, ValueError, AttributeError): pass
    return found

def drop_report(key, boot=BOOT):
    path = f"{boot}/osstudio/berichte/{key}.json"
    if os.path.exists(path):
        with writable_stick(boot) as stick:
            if stick: os.remove(path)


# ---------------------------------------------------------------- remote control from OS Studio

def overview(all_disks, health_of, job, closed={}, task=None, facts=()):
    """What OS Studio shows and needs to choose from. No names of the customer's volumes or files."""
    found = [dict(path=d.path, name=d.name, serial=d.serial, bytes=d.bytes, usb=bool(d.usb), kind=d.kind or "", formats=d.formats or "", files=bool(d.readable_parts), locked=bool(closed.get((d.path, d.serial))),
                  health=health_of.get(d.path, ("unknown", ""))[0], detail=health_of.get(d.path, ("unknown", ""))[1]) for d in all_disks]
    places = [dict(path=p.path, disk=d.path, serial=d.serial, name=(p.label or d.name)[:60], bytes=p.bytes) for d in all_disks for p in d.parts if p.fstype in WRITABLE and p.bytes > 2_000_000_000]
    now = None
    if job:
        r = dict(job.report); active = r["state"] == "running"
        now = dict(key=r["key"], title=r.get("title", ""), state=r["state"], mode=job.mode, step=(job.step if active else r.get("message", ""))[:300], way=job.way if job.mode == "image" else 0, ways=len(WAYS),
                   progress=r.get("progress", 0), rescued=r.get("rescued_bytes", 0), bad=r.get("bad_bytes", 0), speed=round(job.speed) if active else 0)
    return dict(version=1, disks=found[:30], targets=places[:30], job=now, facts=list(facts)[:20],
                task=dict(name=task.name, title=task.report["title"], step=task.step[:300], progress=task.report["progress"]) if task and task.active else None)


class Letterbox:
    """Passwords from OS Studio arrive encrypted for this start of this computer; the server cannot read them."""
    def __init__(self):
        try:
            from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
            from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
            self.private = X25519PrivateKey.generate(); self.public = base64.b64encode(self.private.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
        except ImportError: self.private, self.public = None, ""
    def open(self, data, session):
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PublicKey
        from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
        from cryptography.hazmat.primitives.kdf.hkdf import HKDF
        try:
            shared = self.private.exchange(X25519PublicKey.from_public_bytes(base64.b64decode(data["key"]))); box = base64.b64decode(data["box"])
            key = HKDF(algorithm=hashes.SHA256(), length=32, salt=b"", info=b"osstudio-unlock " + session.encode()).derive(shared)
            return ChaCha20Poly1305(key).decrypt(box[:12], box[12:], None).decode()
        except Exception: raise RuntimeError("Das Passwort kam nicht richtig an. Bitte noch einmal versuchen.") from None


def chosen_disk(data, all_disks):
    source = data.get("source") or {}
    d = next((d for d in all_disks if d.path == source.get("path") and d.serial == source.get("serial") and d.bytes == source.get("bytes")), None)
    if not d: raise RuntimeError("Die gewählte Festplatte ist nicht mehr angeschlossen. Bitte neu auswählen.")
    return d


def chosen(data, all_disks):
    """(disk, target partition) of a start order; only if both are still exactly the ones that were chosen in OS Studio."""
    goal = data.get("target") or {}; d = chosen_disk(data, all_disks)
    t = next((p for p in targets(all_disks, d)[0] if p.path == goal.get("path") and p.disk.serial == goal.get("serial") and p.bytes == goal.get("bytes")), None)
    if not t: raise RuntimeError("Die gewählte Zielfestplatte ist nicht mehr angeschlossen. Bitte neu auswählen.")
    return d, t


class Remote:
    """Shows this computer in OS Studio and carries out orders from there. Uses the login of the reporter.
    After every start all locations see it, until one of them takes it; only that one can send orders."""
    def __init__(self, reporter, state, act, control=lambda on: None):
        self.reporter, self.state, self.act = reporter, state, act       # act(action, data, answer) with answer(ok, text)
        self.control = control                                           # control(on): a location took over this computer or gave it back
        self.session, self.record, self.sent, self.sent_at, self.running = secrets.token_hex(8), None, None, 0, set()
        self.letterbox = Letterbox()
        self.fresh = True                                                # not yet shown since this start

    def start(self): threading.Thread(target=self._loop, daemon=True).start()
    def show(self):
        r = self.reporter; data = dict(self.state()); now = time.monotonic()
        data["stick"], data["home"], data["key"] = r.label, r.access.get("location") or "", self.letterbox.public
        # Order numbers and names are only for the location that took the computer.
        for x in ("job", "task"):
            if data.get(x) and not r.owner: data[x] = dict(data[x], title="")
        if not r.owner: data["facts"] = []
        if self.record and data == self.sent and now - self.sent_at < 15: return
        body = dict(session=self.session, machine=machine(), data=data); path = "/api/collections/rescue_machines/records"
        if not self.record:
            items = r.call("GET", path + "?perPage=1&" + urllib.parse.urlencode({"filter": f"stick='{r.stick}'"}))["items"]
            self.record = items[0]["id"] if items else r.call("POST", path, dict(body, stick=r.stick))["id"]
        if self.fresh: body["location"] = ""
        saved = r.call("PATCH", f"{path}/{self.record}", body); self.sent, self.sent_at, self.fresh = data, now, False
        before = r.owner; self.taken(saved.get("location") or "")
        if r.owner != before: self.show()                        # at once with or without the name of the order

    def taken(self, owner):
        if owner == self.reporter.owner: return
        r = self.reporter; r.owner = owner; self.sent = None
        if owner:                                                # earlier reports of this computer move along
            for report in list(r.central.values()): r.push(report)
        r.wake.set(); self.control(bool(owner))

    def orders(self):
        path = "/api/collections/rescue_commands/records"
        for c in self.reporter.call("GET", path + "?perPage=20&sort=created&" + urllib.parse.urlencode({"filter": f"state='new' && stick='{self.reporter.stick}'"}))["items"]:
            if c["id"] in self.running: continue
            self.running.add(c["id"])
            def answer(ok, text, c=c):
                def send():
                    for _ in range(5):
                        try: self.reporter.call("PATCH", f"{path}/{c['id']}", dict(state="done" if ok else "failed", answer=text[:500])); return
                        except urllib.error.HTTPError as e:
                            if e.code == 404: return                        # withdrawn meanwhile
                        except Exception: pass
                        time.sleep(3)
                threading.Thread(target=send, daemon=True).start()
            if c.get("session") != self.session: answer(False, "Der Rechner wurde inzwischen neu gestartet. Bitte noch einmal versuchen.")
            else: self.taken(c.get("location") or ""); self.act(c.get("action"), self.read(c), answer)

    def read(self, c):
        data = c["data"] if isinstance(c.get("data"), dict) else {}
        if c.get("action") == "unlock":
            try: data = dict(data, secret=self.letterbox.open(data, self.session))
            except RuntimeError as e: data = dict(data, problem=str(e))
        return data

    def step(self):
        """One round; returns the seconds until the next one."""
        if not self.reporter.token: return 3
        try: self.show(); self.orders(); return 4
        except urllib.error.HTTPError as e:
            if e.code == 404 and self.record: self.record = None; return 4      # removed in OS Studio
            return 300 if e.code == 404 else 15                                # the server does not know remote rescue yet
        except Exception: return 10
    def _loop(self):
        while True: time.sleep(self.step())


def known_wifi(folder):
    """Joins the Wi-Fi that was stored on the stick, so a computer without a working screen or keyboard gets online."""
    try:
        with open(os.path.join(folder, "wlan.json"), encoding="utf-8") as f: a = json.load(f)
        name, password = a["name"], a.get("password", "")
    except (OSError, ValueError, KeyError, TypeError): return False
    for _ in range(20):
        if online(): return True
        try: wifi_networks(); wifi_connect(name, password); return True
        except (RuntimeError, OSError, subprocess.SubprocessError): time.sleep(6)
    return False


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


def blank_console():
    """The text screen behind the program shows up for a moment while the computer goes off; keep it black."""
    run("dmesg", "-n", "1", timeout=5)
    try:
        with open("/dev/tty1", "w") as f: f.write("\033[2J\033[3J\033[H\033[?25l")
    except OSError: pass


def lock_keyboard(on):
    """During remote control no key combination leads out of the program, e.g. to a text console."""
    run("setxkbmap", "-option", "srvrkeys:none" if on else "", timeout=15)


def set_keyboard(index):
    layout, variant = KEYBOARDS[index][:2]
    return run("setxkbmap", "-layout", layout, "-variant", variant, timeout=15)[0] == 0


def fitting_size(height):
    return 2.0 if height >= 2000 else 1.6 if height >= 1400 else 1.35 if height >= 1180 else 1.2 if height >= 1020 else 1.1 if height >= 880 else 0.85 if height < 780 else 1.0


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
