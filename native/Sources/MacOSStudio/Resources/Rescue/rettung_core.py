"""OSStudio Revive – disk logic, ddrescue/rsync jobs and reports. No GUI code, so it can be tested anywhere.

Rules: the source disk is switched to read-only before anything touches it, nothing is ever formatted,
and reports contain facts about the job only, never customer files or file names."""
from __future__ import annotations
import bisect, glob, itertools, json, os, re, secrets, shutil, signal, struct, subprocess, threading, time, zlib
import urllib.error, urllib.parse, urllib.request

BOOT = "/run/archiso/bootmnt"
TARGET_MOUNT = "/mnt/osstudio-ziel"
SOURCE_MOUNT = "/mnt/osstudio-quelle"
FOLDER = "OS-Studio-Rettung"
IMAGE, MAP, REPORT = "festplatte.dmg", "festplatte.map", "bericht.json"
WRITABLE = {"exfat": "exFAT"}                              # targets: the one format that Mac, Windows and this system all write
READABLE = {"ntfs", "hfsplus", "hfs", "exfat", "vfat", "ext2", "ext3", "ext4", "xfs", "btrfs", "f2fs", "jfs", "nilfs2", "udf", "iso9660", "apfs"}
NAMES = {"apfs": "APFS", "hfsplus": "Mac OS Extended", "hfs": "Mac OS Standard", "vfat": "FAT32", "exfat": "exFAT", "ntfs": "NTFS", "btrfs": "Btrfs", "xfs": "XFS", "udf": "UDF", "iso9660": "CD/DVD",
         "f2fs": "F2FS", "jfs": "JFS", "nilfs2": "NILFS", "BitLocker": "BitLocker, verschlüsselt", "crypto_LUKS": "LUKS, verschlüsselt", "LVM2_member": "Linux LVM"}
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
            why = f"ist mit {d.formats} formatiert, als Ziel geht nur ExFAT" if d.formats else "ist nicht mit ExFAT formatiert"
            hints.append(f"{d.name} ({size(d.bytes)}) {why}. Am Mac im Festplattendienstprogramm als ExFAT formatieren, dabei wird sie gelöscht.")
    return usable, hints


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


class Gone(Exception): pass                                            # the file's content was never on this disk (iCloud)


class Apfs:
    """Read-only view of an APFS container."""
    INODE, XATTR, EXTENT, NAME = 3, 4, 8, 9
    ROLES = {0: "", 1: "System", 2: "User", 4: "Recovery", 8: "VM", 0x10: "Preboot", 0x20: "Installer", 0x40: "Data", 0x80: "Baseband", 0xC0: "Update", 0x100: "xART", 0x140: "Hardware", 0x180: "Backup", 0x2C0: "Prelogin"}

    def __init__(self, path):
        self.fd = os.open(path, os.O_RDONLY); self.block = 4096; self.broken = 0; self.nodes = {}; self.volumes = []
        try: self._open()
        except BaseException: self.close(); raise
    def close(self): os.close(self.fd)
    def __enter__(self): return self
    def __exit__(self, *_): self.close()

    def raw(self, number, count=1):
        data = os.pread(self.fd, self.block * count, number * self.block)
        if len(data) != self.block * count: raise OSError(5, "short read")
        return data

    def object(self, number):
        """A block of the file system itself; its checksum must be right."""
        for attempt in (0, 1):
            try: data = self.raw(number); break
            except OSError:
                if attempt: raise ValueError("unreadable")
        total = second = 0; words = struct.unpack(f"<{self.block // 4 - 2}I", data[8:]); m = 0xFFFFFFFF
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
            if len(found) > len(best): best = found
            if len(found) == len(wanted): break
        self.volumes = best

    def _volume(self, number):
        d = self.object(number)
        if d[32:36] != b"APSB": raise ValueError("no volume")
        role = struct.unpack_from("<H", d, 964)[0]; features = struct.unpack_from("<Q", d, 56)[0]
        return dict(name=d[704:960].split(b"\0")[0].decode("utf-8", "replace") or "Mac", role=self.ROLES.get(role, "Other"), encrypted=not struct.unpack_from("<Q", d, 264)[0] & 1, omap=struct.unpack_from("<Q", d, 128)[0],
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

    def _map(self, number):
        """Object map: {object: block}, only the newest version of each."""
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
                if oid not in newest or newest[oid][0] < xid: newest[oid] = (xid, None if flags & 1 else place)
        return {k: v[1] for k, v in newest.items() if v[1] is not None}

    def open(self, volume):
        self.volume = volume; self.nodes = {}; self.broken = 0; self.places = self._map(volume["omap"])

    def _node(self, oid):
        """(level, [(object, type)], entries) of a node of the file tree, the last ones are kept."""
        node = self.nodes.get(oid)
        if node is None:
            place = oid if self.volume["sealed"] else self.places.get(oid)
            if place is None: raise ValueError("missing node")
            try: level, entries = self._entries(self.object(place))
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
            at = struct.unpack_from("<Q", key, 8)[0]; size_, start = struct.unpack_from("<QQ", value); size_ = min(size_ & (1 << 56) - 1, max(0, length - at))
            if not start: continue                                         # a hole
            for done in range(0, size_, 1 << 20):
                want = min(1 << 20, size_ - done); place = start * self.block + done
                try:
                    data = os.pread(self.fd, want, place)
                    if len(data) != want: raise OSError(5, "short read")
                    write(at + done, data)
                except OSError as e:
                    if e.filename or e.errno not in (5, 61, 84): raise
                    for piece in range(0, want, self.block):               # only the bad blocks are lost
                        n = min(self.block, want - piece)
                        try: data = os.pread(self.fd, n, place + piece)
                        except OSError: data = b""
                        if len(data) == n: write(at + done + piece, data)
                        else: errors.append(at + done + piece)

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
CLOSED = {"BitLocker", "crypto_LUKS", "LVM2_member"}      # only a password opens these


class Job:
    """One rescue. Runs in its own thread; `changed(job)` is called from there on every update."""
    def __init__(self, disk, target, mode, title, changed, health=("unknown", ""), resume=None):
        self.disk, self.target, self.mode, self.changed = disk, target, mode, changed
        self.stopping = False
        self.process = None
        self.speed = 0.0
        self.step = ""
        self.way, self.skipping, self.skipped = 0, False, False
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

    def skip(self):
        """Give up the current way and go on with the next one."""
        self.skipping = self.skipped = True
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
            raise RuntimeError(f"Auf „{self.target.name}“ sind nur {size(self.target.free)} frei, gebraucht werden {size(need)}. Frühere Rettungen lassen sich in der Übersicht löschen.")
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
        if {p.fstype for p in self.disk.parts} & CLOSED: return ""
        self.step = "Das gerettete Abbild wird geprüft"; self.changed(self)
        code, out, _ = run("losetup", "--read-only", "--find", "--partscan", "--show", image)
        loop = out.strip()
        if code != 0 or not loop: return ""
        place = os.path.join(SOURCE_MOUNT, "abbild"); os.makedirs(place, exist_ok=True)
        try:
            run("udevadm", "settle", timeout=20)
            for path in glob.glob(loop + "p*") or [loop]:
                kind = run("blkid", "-p", "-o", "value", "-s", "TYPE", path)[1].strip()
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

    def _mount(self, kind, path, root):
        for fs, options in {"ntfs": [("ntfs3", "ro"), ("ntfs-3g", "ro"), ("ntfs3", "ro,force")], "ext3": [("ext4", "ro,noload")], "ext4": [("ext4", "ro,noload")], "hfsplus": [("hfsplus", "ro"), ("hfsplus", "ro,force")],
                            "xfs": [("xfs", "ro,norecovery")], "btrfs": [("btrfs", "ro,rescue=nologreplay"), ("btrfs", "ro,rescue=all")]}.get(kind, [(kind, "ro")]):
            if run("mount", "-t", fs, "-o", options, path, root)[0] == 0: return True
        return False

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
            if locked and not apfs_done and not mounted: switch = "Die Festplatte ist mit FileVault verschlüsselt."; return
            if not mounted and not apfs_done: switch = "Das Dateisystem ist beschädigt und lässt sich nicht öffnen."; return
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
                    self.report.update(rescued_bytes=done, progress=min(0.99, round((done - apfs_done) / total, 4)))
                skip = [x for s in SKIP for x in ("--exclude", s)]
                code, error = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *skip, root + "/", goal + "/"], update)
                update(); copied_before = self.report["rescued_bytes"]
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                for again in range(2):                           # only what is missing is read once more
                    if code != 23 or self.stopping: break
                    self.step = f"Dateien von „{p.label or name}“, die nicht lesbar waren, werden erneut versucht"
                    code, error = self._watch(["rsync", "-rt", "--partial", "--modify-window=2", *skip, root + "/", goal + "/"], update)
                if self.stopping: return self.finish("paused", "Angehalten. Die bisher kopierten Dateien sind auf der Zielfestplatte.")
                errors += len(re.findall(r"^rsync: .*(?:failed|errors)", error, re.M))
                if code not in (0, 23, 24): raise RuntimeError(self._reason(error) or f"Kopieren abgebrochen (Code {code}).")
            missing = len(parts) - len(mounted) + (1 if locked else 0)
            if (errors or missing) and self.target.free > self.disk.bytes + 200_000_000: switch = "Nicht alle Dateien waren lesbar."; return
            notes = ([("1 Datei ließ" if errors == 1 else f"{errors} Dateien ließen") + " sich nicht kopieren (siehe protokoll.txt)"] if errors else []) + ([f"{missing} Bereich(e) nicht lesbar"] if missing else [])
            self.report["progress"] = 1
            self.finish("done", "Dateien kopiert." if not notes else "Dateien kopiert, aber: " + ", ".join(notes) + ". Für den Rest „Ganze Festplatte“ verwenden.")
        finally:
            for _, root in mounted: run("umount", root)
            if switch: self._instead(switch)

    def _apfs(self, part):
        """Copies the files of an APFS container. Returns (bytes, missing files); bytes is False if everything is encrypted."""
        self.step = "Mac-Dateisystem APFS wird gelesen"; self.changed(self); stop = lambda: self.stopping
        try: box = Apfs(part.path)
        except (ValueError, OSError, struct.error): return 0, 1
        with box, open(os.path.join(self.folder, "protokoll.txt"), "a", encoding="utf-8") as log:
            volumes = user_volumes(box.volumes); saved = lost = cloud = 0
            if volumes and all(v["encrypted"] for v in volumes): return False, 0
            for v in volumes:
                if self.stopping: break
                if v["encrypted"]: lost += 1; log.write(f"verschlüsselt: {v['name']}\n"); continue
                self.step = f"Dateien von „{v['name']}“ werden aufgelistet"; self.changed(self)
                try: box.open(v); files = [f for f in box.files(stop) if not re.match(r"(\.Trashes|\.Spotlight-V100|\.fseventsd|\.DocumentRevisions-V100|private/var/vm)(/|$)", f[0])]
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
        self.label = ""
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
        self.token, self.stick, self.location, self.label = a["token"], a["record"]["id"], a["record"]["location"], a["record"].get("label", "")

    def send(self, report):
        body, key = {k: report[k] for k in FIELDS if k in report}, report["key"]
        if key not in self.records:
            query = urllib.parse.urlencode({"filter": f"key='{key}'", "perPage": 1})
            items = self.call("GET", "/api/collections/rescue_jobs/records?" + query)["items"]
            if items: self.records[key] = items[0]["id"]
        if key in self.records:
            body.pop("key")
            if self.owner: body["location"] = self.owner        # a report moves along when a location takes the computer
            self.call("PATCH", "/api/collections/rescue_jobs/records/" + self.records[key], body)
        else:
            body.update(stick=self.stick, location=self.owner or self.location)
            self.records[key] = self.call("POST", "/api/collections/rescue_jobs/records", body)["id"]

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
            home = not self.owner or self.owner == self.location
            self.status(True, "Verbunden mit " + (home and self.access.get("location") or "der Werkstatt"))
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


# ---------------------------------------------------------------- remote control from OS Studio

def overview(all_disks, health_of, job):
    """What OS Studio shows and needs to choose from. No names of the customer's volumes or files."""
    found = [dict(path=d.path, name=d.name, serial=d.serial, bytes=d.bytes, usb=bool(d.usb), kind=d.kind or "", formats=d.formats or "", files=bool(d.readable_parts),
                  health=health_of.get(d.path, ("unknown", ""))[0], detail=health_of.get(d.path, ("unknown", ""))[1]) for d in all_disks]
    places = [dict(path=p.path, disk=d.path, serial=d.serial, name=(p.label or d.name)[:60], bytes=p.bytes) for d in all_disks for p in d.parts if p.fstype in WRITABLE and p.bytes > 2_000_000_000]
    now = None
    if job:
        r = dict(job.report); active = r["state"] == "running"
        now = dict(key=r["key"], title=r.get("title", ""), state=r["state"], mode=job.mode, step=(job.step if active else r.get("message", ""))[:300], way=job.way if job.mode == "image" else 0, ways=len(WAYS),
                   progress=r.get("progress", 0), rescued=r.get("rescued_bytes", 0), bad=r.get("bad_bytes", 0), speed=round(job.speed) if active else 0)
    return dict(version=1, disks=found[:30], targets=places[:30], job=now)


def chosen(data, all_disks):
    """(disk, target partition) of a start order; only if both are still exactly the ones that were chosen in OS Studio."""
    source, goal = data.get("source") or {}, data.get("target") or {}
    d = next((d for d in all_disks if d.path == source.get("path") and d.serial == source.get("serial") and d.bytes == source.get("bytes")), None)
    if not d: raise RuntimeError("Die gewählte Festplatte ist nicht mehr angeschlossen. Bitte neu auswählen.")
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
        self.fresh = True                                                # not yet shown since this start

    def start(self): threading.Thread(target=self._loop, daemon=True).start()
    def show(self):
        r = self.reporter; data = dict(self.state()); now = time.monotonic()
        data["stick"], data["home"] = r.label, r.access.get("location") or ""
        # Order numbers and names are only for the location that took the computer.
        if data.get("job") and not r.owner: data["job"] = dict(data["job"], title="")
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
        self.reporter.owner = owner; self.sent = None; self.reporter.wake.set(); self.control(bool(owner))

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
            else: self.taken(c.get("location") or ""); self.act(c.get("action"), c.get("data") if isinstance(c.get("data"), dict) else {}, answer)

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
