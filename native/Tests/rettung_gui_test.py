#!/usr/bin/env python3
"""Opens every page of the rescue program with a stand-in for GTK, so mistakes in rarely used paths show up without a rescue PC."""
import os, sys, types, tempfile
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../Sources/MacOSStudio/Resources/Rescue"))

class W:
    """A widget that accepts everything, keeps its text, children and click handlers."""
    all = []
    def __init__(self, *a, **k): self.text = k.get("label") or ""; self.kids = []; self.parent = None; self.click = None; self.on = True; self.classes = set(); W.all.append(self)
    def get_style_context(self): return self
    def add_class(self, c): assert isinstance(c, str); self.classes.add(c)
    def remove_class(self, c): self.classes.discard(c)
    def set_text(self, t): assert isinstance(t, str), t; self.text = t
    def get_text(self): return self.text
    def _add(self, w, *a): assert isinstance(w, W) and w.parent is None, "packed twice"; w.parent = self; self.kids.append(w)
    add = pack_start = pack_end = attach = add_overlay = set_center_widget = _add
    def remove(self, w): w.parent = None; self.kids.remove(w)
    def destroy(self):
        if self.parent: self.parent.remove(self)
    def get_parent(self): return self.parent
    def response(self, n): self.answered = n
    def get_child(self): return self.kids[0] if self.kids else None
    def get_children(self): return list(self.kids)
    def connect(self, name, f, *a): self.click = f if name == "clicked" else self.click
    def set_sensitive(self, on): self.on = on
    def get_sensitive(self): return self.on
    def get_allocated_width(self): return W.width
    def get_allocated_height(self): return 800
    def get_width(self): return W.width
    def get_height(self): return 800
    def set_property(self, *a): pass
    def new_from_icon_name(self, *a): return W()
    def __getattr__(self, name):
        if name.startswith("__"): raise AttributeError(name)
        return lambda *a, **k: W()
W.width = 1280
class Dialog(W):
    answers = []; seen = []
    def __init__(self, *a, **k): super().__init__(); self.box = W()
    def get_content_area(self): return self.box
    def run(self): Dialog.seen.append(self); return Dialog.answers.pop(0) if Dialog.answers else 1
class Space:
    def __init__(self, **k): self.__dict__.update(k)
    def __getattr__(self, name): return E()
class E:
    def __getattr__(self, name): return name
class Image(W):
    @staticmethod
    def new_from_icon_name(*a): return Image()
    @staticmethod
    def new_from_pixbuf(*a): return Image()
later = []
def factory(cls=W): return cls
class Screen(W):
    get_default = staticmethod(lambda: W())
class Style(W): add_provider_for_screen = staticmethod(lambda *a: None)
class Css(W):
    def load_from_data(self, b): text = b.decode(); assert text.count("{") == text.count("}"); assert not __import__("re").search(r"\.\d+\.|[^\d]\.\d+px", text), "size"; Css.last = text
class Pixbuf(W): new_from_file_at_scale = staticmethod(lambda *a: W())
class Loader(W):
    def write(self, b): import xml.dom.minidom; xml.dom.minidom.parseString(b)
Gtk = Space(Widget=W, Window=W, Label=W, Box=W, Button=W, Grid=W, FlowBox=W, Entry=W, CheckButton=W, Layout=W, ProgressBar=W, Overlay=W, Popover=W, Spinner=W, ScrolledWindow=W, SizeGroup=W, Image=Image, Dialog=Dialog, CssProvider=Css, StyleContext=Style, Settings=Screen, STYLE_PROVIDER_PRIORITY_APPLICATION=1)
GLib = Space(idle_add=lambda f, *a: later.append(lambda: f(*a)), timeout_add=lambda ms, f: later.append(f), Error=type("Error", (Exception,), {}))
gi = types.ModuleType("gi"); gi.require_version = lambda *a: None; rep = types.ModuleType("gi.repository")
for n, v in dict(Gtk=Gtk, GLib=GLib, Gdk=Space(Screen=Screen), GdkPixbuf=Space(Pixbuf=Pixbuf, PixbufLoader=Loader), Pango=Space(EllipsizeMode=E())).items(): setattr(rep, n, v)
sys.modules.update({"gi": gi, "gi.repository": rep})
import rettung as r, rettung_core as core

def disk(path, name, usb, parts): return core.Disk({"path": path, "name": path[5:], "model": name, "size": 10**12, "tran": "usb" if usb else "sata", "type": "disk", "serial": path, "rota": True, "children": parts})
part = lambda path, fs, label: {"path": path, "name": path[5:], "type": "part", "fstype": fs, "label": label, "size": 9 * 10**11}
full = [disk("/dev/sda", "KAPUTT", False, [part("/dev/sda1", "hfsplus", "Macintosh HD")]), disk("/dev/sdb", "ZIEL", True, [part("/dev/sdb1", "exfat", "Sicherung")]), disk("/dev/sdc", "APFS", True, [part("/dev/sdc1", "apfs", "")])]
stock = list(full)
modes = {"current": (1280, 800)}
core.kept_reports = lambda *a: []; core.keep_report = lambda *a: True; core.drop_report = lambda *a: None; core.profile = lambda d, h: [["Modell", "MacBookPro14,1"], ["Prozessor", "Intel i5 · 4 Kerne"], ["Akku", "82 % der ursprünglichen Kapazität"]]; core.disks = lambda: list(stock); core.health = lambda d: ("bad", "Defekte Sektoren"); core.online = lambda: "WLAN „Laden“"; core.run = lambda *a, **k: (0, "", "")
core.screens = lambda: [{"name": "eDP-1", "modes": [(2560, 1600), (1280, 800)], "best": (2560, 1600), "current": modes["current"], "main": True}]
def set_mode(name, m): modes["current"] = tuple(m)
core.set_mode = set_mode; core.wifi_networks = lambda: [("Laden", 80, True), ("Gast", 20, False)]; core.wifi_connect = lambda n, p: None; core.save_settings = lambda f, s: True
locks = []; core.lock_keyboard = locks.append
core.machine = lambda: "Apple MacBookPro14,1"
r.HERE = tempfile.mkdtemp(); r.traceback.print_exc = lambda: (_ for _ in ()).throw(sys.exc_info()[1])
class Now:                                                      # background work runs at once
    def __init__(self, target, daemon=True): self.start = target
r.threading.Thread = Now
def settle(limit=60):
    for _ in range(limit):
        if not later: return
        for f in [later.pop(0) for _ in range(len(later))]:
            if f() is True and f.__name__ not in ("tick", "refresh"): later.append(f)      # like GTK timers; the clock never ends
def tree(w):
    yield w
    for k in w.kids: yield from tree(k)
def texts(a): return [w.text for w in tree(a) if w.text]
def press(a, text):
    found = [w for w in tree(a) if w.click and w.on and text in texts(w)]; assert found, (text, texts(a)); found[0].click(found[0]); settle()

a = r.App(); assert a.section == "start"; settle(); assert a.section == "assistant" and "Willkommen bei OSStudio Revive" in texts(a)
press(a, "Hell"); assert a.settings["theme"] == "light"; press(a, "Dunkel"); press(a, "Groß"); assert a.zoom == 1.25 and "font-size: 35px" in Css.last; press(a, "Normal")
Dialog.answers = [2]; press(a, "2560 × 1600"); assert modes["current"] == (2560, 1600) and a.settings["screens"], "kept"
a.settings["screens"].clear(); Dialog.answers = [1]; press(a, "1280 × 800"); assert modes["current"] == (2560, 1600) and not a.settings["screens"], "goes back"
press(a, "Weiter"); press(a, "Apple-Tastatur"); assert a.settings["keyboard"] == 1
press(a, "Weiter"); assert "Laden" in texts(a); Dialog.answers = [1]; press(a, "Laden"); press(a, "Weiter"); assert "WLAN „Laden“" in texts(a); press(a, "Zurück"); press(a, "Weiter"); press(a, "Los geht’s")
assert a.section == "home" and "3 Festplatten" in texts(a) and "WLAN „Laden“" in texts(a) and a.key() in a.settings["screens"]
for W.width in (2560, 1280, 800):                               # wide, normal, stacked
    for page in ("home", "wifi", "settings", "rescue"): a.go(page); settle()
W.width = 1280; assert "Defekt" in texts(a) and not a.go_button.on
press(a, "KAPUTT"); assert a.source is stock[0] and a.target.path == "/dev/sdb1" and a.go_button.on and any("APFS" in t for t in texts(a)) and any("Netzlaufwerk" in t for t in texts(a)); press(a, "Nur Dateien"); assert a.mode == "files"; press(a, "Ganze Festplatte")
Dialog.seen.clear(); press(a, "Rettung starten"); assert Dialog.seen, "a name is needed"
a.entry.text = a.title_text = "4711"
class Target:
    root = "/nonexistent"; name = "Sicherung"
    def __init__(self, p): pass
    def mount(self): pass
    def unmount(self): return True
class Job:
    active = property(lambda s: s.report["state"] == "running")
    def __init__(self, d, t, mode, title, changed, health, resume, pick=None, search=None): self.pick = pick; self.search = search; self.disk, self.target, self.mode, self.changed, self.resume, self.speed, self.step = d, t, mode, changed, resume, 5e7, "Lesen"; self.way = 3; self.report = dict(key="k", title=title, state="running", progress=.42, rescued_bytes=4.2e11, bad_bytes=0, health=health[0], health_detail=health[1], message="")
    def start(self): self.changed(self)
    def stop(self): self.report.update(state="paused", message="Angehalten"); self.changed(self)
core.Target, core.Job = Target, Job; core.saved_reports = lambda root: []; core.resumable = lambda root, d: ("x", {"progress": .3}); r.time.sleep = lambda s: None
Dialog.answers = [2]; press(a, "Rettung starten"); assert a.job.resume and "Weg 3 von 6" in texts(a) and "42 %" in texts(a) and "420 GB" in texts(a)
Dialog.answers = [2]; skipped = []; Job.skip = lambda s: skipped.append(1); press(a, "Nächsten Weg versuchen"); assert skipped
a.go("home"); settle(); assert "Rettung · 42 %" in texts(a) and "Läuft" in texts(a) and a.badge.text == "42 %"; a.job.report["progress"] = .5; a.update(); assert "Rettung · 50 %" in texts(a) and a.badge.text == "50 %"; a.job.report["progress"] = .42; a.go("rescue"); settle()
Dialog.answers = [2]; press(a, "Anhalten"); assert "Angehalten" in texts(a) and "Die Zielfestplatte kann jetzt abgezogen werden." in texts(a)
# rescue onto a network share instead of a target disk
paused = a.job; nt = core.NetworkTarget("smb", "10.0.0.1", "teile", "", "u", "p"); nt.mount = lambda: None; nt.root = "/nonexistent"
a.job = None; a.target = nt; a.mode = "files"; a.show_rescue(); settle(); assert "10.0.0.1/teile" in texts(a) and a.go_button.on and a.tname(nt) == "10.0.0.1/teile"
a.entry.text = a.title_text = "4799"; press(a, "Rettung starten"); settle(); assert a.job and a.job.target is nt and a.job.mode == "files"
a.job = paused; a.title_text = ""      # back to the paused rescue for the next step
a.go("settings"); settle(); a.go("rescue"); settle(); press(a, "Nächste Festplatte"); assert a.job is None and a.source is None and a.title_text == ""
stock.clear(); a.find_disks(); settle(); assert any("Keine Festplatte gefunden" in t for t in texts(a))
def broken(): raise RuntimeError("lsblk fehlt")
r.traceback.print_exc = lambda: None; core.disks = broken; a.find_disks(); settle(); assert "lsblk fehlt" in texts(a); a.go("home"); settle()
# Encrypted disk and only some folders
class Folders:
    open = 0
    def __init__(self, d): Folders.open += 1; self.places = {"/dev/sda1": ("Windows", None)}
    def groups(self): return {"documents": 2, "pictures": 1}
    def names(self, v, p): return {"": ["Users", "Fotos"], "Users": ["Anna"]}.get(p, [])
    def close(self): Folders.open -= 1
opened = []; core.disks = lambda: list(full); core.Folders = Folders; core.locked = lambda d: ["BitLocker"] if d.path == "/dev/sda" and not opened else []
def unlock(d, secret):
    if secret != "richtig": raise RuntimeError("Das Passwort stimmt nicht.")
    opened.append(secret)
core.unlock = unlock; a.job = None; a.crypt = {}; a.source = a.target = None; a.go("home"); settle(); a.find_disks(); settle(); a.choose_source(a.disks[0]); settle(); assert "Mit Passwort öffnen …" in texts(a)
a.open_locks(a.source, "richtig"); a.show_rescue(); settle(); assert "Mit Passwort öffnen …" not in texts(a)
press(a, "Nur bestimmte Ordner"); assert "Dokumente" in texts(a) and "Musik" not in texts(a) and "Fotos" in texts(a) and Folders.open == 1
press(a, "Dokumente"); press(a, "Fotos"); assert a.draft == {"groups": ["documents"], "paths": [["/dev/sda1", "Fotos"]]}; press(a, "✓  Dokumente"); press(a, "Bilder"); press(a, "Auswahl übernehmen")
assert a.mode == "pick" and a.pick == {"groups": ["pictures"], "paths": [["/dev/sda1", "Fotos"]]} and Folders.open == 0 and "Ausgewählt: Bilder, Fotos" in texts(a)
press(a, "Nur bestimmte Ordner"); press(a, "✓  Bilder"); press(a, "Abbrechen"); assert a.mode == "pick" and a.pick["groups"] == ["pictures"] and Folders.open == 0; a.pick_mode("image"); settle(); a.source = a.target = None
replies = []; a.order("unlock", dict(problem="kaputt"), lambda ok, text: replies.append((ok, text))); assert replies == [(False, "kaputt")]
core.chosen_disk = lambda data, disks: disks[0]; a.order("unlock", dict(secret="falsch"), lambda ok, text: replies.append((ok, text))); settle(); assert replies[-1] == (False, "Das Passwort stimmt nicht."); a.order("unlock", dict(secret="richtig"), lambda ok, text: replies.append((ok, text))); settle(); assert replies[-1][0]
a.go("home"); settle()
# Earlier rescues: one, all, cancelled, from OS Studio
saved = [dict(key=k, title=k.upper(), disk="KAPUTT", state=s, started=1.7e9, bytes=5 * 10**9, target="Sicherung", part=None) for k, s in (("a1", "done"), ("b2", "paused"), ("c3", "failed"))]; removed = []
def delete_earlier(disks, name, keys): removed.append((name, sorted(keys))); saved[:] = [x for x in saved if x["key"] not in keys]; return set(keys)
core.disks = lambda: []; core.earlier = lambda disks: list(saved); core.delete_earlier = delete_earlier; a.job = None
press(a, "Frühere Rettungen"); assert a.section == "saved" and "A1" in texts(a) and "Alle 3 löschen …" in texts(a)
Dialog.answers = [1]; press(a, "Löschen …"); assert not removed; Dialog.answers = [2]; press(a, "Löschen …"); assert removed == [("Sicherung", ["a1"])] and "A1" not in texts(a) and a.section == "saved"
replies = []; a.order("delete", dict(target="Sicherung", keys=["b2"]), lambda ok, text: replies.append((ok, text))); settle(); assert replies == [(True, "b2")]; a.order("delete", dict(target="Sicherung", keys=[]), lambda ok, text: replies.append((ok, text))); assert replies[-1][0] is False
a.go("saved"); settle(); assert "C3" in texts(a) and not any("Alle" in t for t in texts(a)); Dialog.answers = [2]; press(a, "Löschen …"); assert any("Keine früheren Rettungen" in t for t in texts(a)); a.go("home"); settle()
# Remote control: covered, everything below is off, only restart and power off react
open_question = a.asked = W(); a.remote_control(True); settle(); shown = texts(a.lock); assert "Fernwartung gestartet" in shown and "Bitte warten" in shown and locks == [True] and open_question.answered == 0
a.asked = None; assert [w for w in tree(a.lock) if w.click] and {t for w in tree(a.lock) if w.click for t in texts(w)} == {"Neu starten", "Herunterfahren"}
Dialog.seen.clear(); assert a.ask("x", "y", "z") is False and not Dialog.seen; a.wifi_login("Laden", True); assert not Dialog.seen
answers = []; core.disks = lambda: list(again); again = [disk("/dev/sda", "KAPUTT", False, [part("/dev/sda1", "hfsplus", "Macintosh HD")]), disk("/dev/sdb", "ZIEL", True, [part("/dev/sdb1", "exfat", "Sicherung")])]
seen = core.overview(again, {}, None); a.order("start", dict(source=seen["disks"][0], target=seen["targets"][0], mode="image", title="Fern", resume=True), lambda ok, text: answers.append(ok)); settle(); assert answers == [True] and a.job.active and a.lock
a.uncover(); a.cover(); assert "Lesen" in texts(a.lock); a.job.stop(); a.uncover(); a.cover(); settle(); assert "Rettung angehalten" in texts(a.lock)
Dialog.answers = [1]; press(a.lock, "Herunterfahren"); assert Dialog.seen and a.section != "off"
a.remote_control(False); settle(); assert a.lock is None and locks == [True, False]; a.go("home"); settle()
Dialog.answers = [1]; a.power_off(); assert a.section == "home"; Dialog.answers = [2]; a.power_off(restart=True); settle(); assert a.section == "off"
print("Oberfläche des Rettungsprogramms: alle Seiten geöffnet, alle Prüfungen bestanden")
# The other tools: every page opens, destroying needs the typed word, results reach the screen
class Task(core.Task):
    def start(self): self.changed(self)
def tool(kind, base=Task):
    return type(kind, (base,), dict(kind=kind, name=kind, __init__=lambda self, *a: (core.Task.__init__(self, "t", [x for x in a if callable(x)][0], next((x for x in a if isinstance(x, core.Disk)), None)), setattr(self, "found", [("Eicar", "/x/y")]), setattr(self, "fixes", []), setattr(self, "offers", ["ntfs", "entry"]), setattr(self, "args", a), setattr(self, "automatic", False), None)[-1]))
real = core.Windows; core.Erase, core.VirusScan = tool("erase"), tool("virus"); core.Windows = tool("windows"); core.Windows.FIXES = real.FIXES; core.VirusScan.ready = staticmethod(lambda: False); problem = core.Clone.problem; core.Clone = tool("clone"); core.Clone.problem = staticmethod(problem)
a.job = a.task = None; core.Target = Target; core.Job = lambda d, t, mode, title, changed, health, resume, pick=None, search=None: (jobs.append(search), Job(d, t, mode, title, changed, health, resume, pick))[1]; jobs = []; Job.search = "photos"
for W.width in (2560, 1280, 800):
    for page in ("home", "undelete", "clone", "erase", "virus", "windows", "test", "intake", "profile", "stress", "restore", "saved"): a.go(page); settle(); assert a.section == page, (page, a.section)
W.width = 1280; a.go("home"); settle(); assert any("Intel i5" in x for x in texts(a)) and "Akku 82 %" in texts(a); a.title_text = "4711"
a.go("erase"); settle(); assert not [w for w in tree(a) if "Endgültig löschen …" in texts(w) and w.click][0].on; press(a, "KAPUTT"); Dialog.answers = [1]; press(a, "Endgültig löschen …"); assert a.task is None, "without the word nothing starts"
a.confirm = lambda *k: asked.append(k[0].name) or True; asked = []; press(a, "Endgültig löschen …"); assert asked == ["KAPUTT"] and a.task.active and a.busy() and a.section == "erase"
a.go("home"); settle(); assert any("erase · 0 %" in t for t in texts(a)); a.go("clone"); settle(); assert a.section == "erase", "while it runs the running tool is shown"
said = []; a.order("start", {"title": "x", "mode": "image"}, lambda ok, t: said.append((ok, t))); assert not said[0][0]
a.task.add("Prüfung", "good", "leer"); a.task.finish("done", "Gelöscht."); settle(); assert "Gelöscht." in texts(a) and "leer" in texts(a); press(a, "Fertig"); assert a.task is None and a.section == "home"
a.title_text = "4711"; a.go("clone"); settle(); press(a, "KAPUTT"); [w for w in tree(a) if w.click and "ZIEL" in texts(w)][-1].click(a); settle(); asked.clear(); press(a, "Klonen starten …"); assert asked == ["ZIEL"] and a.task.args[1].name == "ZIEL" and a.task.args[4] is False; a.task.finish("failed", "x"); settle(); a.close_task(); settle()
a.title_text = "4711"; a.go("virus"); settle(); press(a, "KAPUTT"); Dialog.answers = [2]; press(a, "Scan starten"); a.task.finish("done", "1"); settle(); assert "/x/y" in texts(a); a.close_task(); settle()
a.title_text = "4711"; a.go("windows"); settle(); press(a, "KAPUTT"); press(a, "Untersuchen"); a.task.finish("done", "1"); settle(); assert "Ausgewähltes reparieren …" in texts(a); a.close_task(); settle()
a.title_text = "4711"; a.go("undelete"); settle(); press(a, "KAPUTT"); press(a, "Suche starten"); assert jobs == ["photos"] and a.job.active; a.job.stop(); settle(); a.next(); settle()
core.HardwareTest = tool("test", core.HardwareTest); core.HardwareTest.start = Task.start; a.title_text = "4711"; a.go("test"); settle(); press(a, "Test starten"); assert "Von Hand prüfen" in texts(a)
press(a, "Testen"); assert a.keytest; [a.key_pressed(a, Space(hardware_keycode=k)) for k in list(a.keytest)[:40]]; assert "40 von 77 Tasten" in texts(a) or a.key_count.text.startswith("40 von"), a.key_count.text; Dialog.answers = [2]; [a.key_pressed(a, Space(hardware_keycode=9)) for _ in range(3)]; settle(); assert a.task.report["data"]["results"][-1][:2] == ["Tastatur", "bad"]
press(a, "Ansehen"); Dialog.answers = [3]; [a.key_pressed(a, None) for _ in range(5)]; settle(); assert a.task.report["data"]["results"][-1][:2] == ["Bildschirm", "good"] and not a.painting
core.play_test_tone = lambda: True; Dialog.answers = [3]; press(a, "Abspielen"); press(a, "Test abschließen"); assert a.task.report["message"] == "1 Fehler gefunden."; press(a, "Fertig")
core.Intake = tool("intake"); a.title_text = "4711"; a.go("intake"); settle(); press(a, "Annahme-Check starten"); settle(); assert a.task.kind == "intake"; a.task.report["data"]["facts"] = [["Modell", "Mac"]]; a.task.add("Festplatte", "good", "ok"); a.task.finish("done", "Alles in Ordnung."); settle(); assert "Modell" in texts(a) and "Alles in Ordnung." in texts(a); press(a, "Fertig")
core.Profile = tool("profile"); a.title_text = "4711"; a.go("profile"); settle(); press(a, "In die Werkstatt übernehmen"); a.task.finish("done", "ok"); settle(); press(a, "Fertig")
core.Stress = tool("stress", core.Stress); core.Stress.start = Task.start; core.Stress.finish = core.Task.finish; core.Stress.warm = []; a.go("stress"); settle(); press(a, "4 Stunden"); press(a, "Test starten"); settle(); assert a.task is None or a.task.kind != "stress", "needs a name"
a.title_text = "4711"; a.go("stress"); settle(); press(a, "Test starten"); assert a.task.args[3] == 4 * 3600; a.task.warm = [(0, 50), (60, 96)]; a.task.changed(a.task); settle(); assert "Temperatur · 96 °C" in texts(a); a.task.finish("done", "ok"); settle(); assert "Temperatur · 96 °C" in texts(a); press(a, "Fertig")
# Putting files back: choices appear one after the other, nothing starts without all of them
core.disks = lambda: list(again); again = [disk("/dev/sda", "NEU", False, [part("/dev/sda1", "ntfs", "Windows")]), disk("/dev/sdb", "ZIEL", True, [part("/dev/sdb1", "exfat", "Sicherung")])]
core.earlier = lambda disks: [dict(key="k1", title="Meier", disk="Alt", state="done", started=0, bytes=5, target="Sicherung", part=again[1].parts[0])]
core.owners = lambda part, key: [dict(id="/Users/anna", name="anna", groups=["desktop", "downloads"], rest=True), dict(id="/Users/ben", name="ben", groups=["music"], rest=False)]
core.new_homes = lambda d: [dict(part="/dev/sda1", home="Users/N", name="Neuer Benutzer", system="Windows")]
problem = core.Restore.problem; core.Restore = tool("restore"); core.Restore.problem = staticmethod(problem); core.Restore.lost = ["alt/kaputt.jpg"]
a.title_text = ""; a.choice.clear(); a.go("restore"); settle(); go = lambda: [w for w in tree(a) if w.click and "Zurückspielen …" in texts(w)][-1]; assert not go().on
press(a, "Meier"); settle(); assert "anna" in texts(a) and a.title_text == "Meier" and not go().on; press(a, "NEU"); settle(); assert "Neuer Benutzer" in texts(a) and go().on and a.choice["restore"]["groups"] == {"desktop"}, a.choice
Dialog.answers = [1]; go().click(a); assert a.task is None; Dialog.answers = [2]; go().click(a); assert a.task.kind == "restore" and a.task.args[1] == "k1" and a.task.args[4] == {"/Users/anna"}; a.task.finish("done", "ok"); settle(); assert "alt/kaputt.jpg" in texts(a); press(a, "Fertig")
a.go("saved"); settle(); press(a, "Zurückspielen …"); settle(); assert a.section == "restore" and a.choice["restore"]["rescue"]["key"] == "k1"; a.go("home"); settle()
# a whole backup image onto a disk
wi_problem = core.WriteImage.problem; core.WriteImage = tool("backup"); core.WriteImage.problem = staticmethod(wi_problem); core.image_backups = lambda disks: [dict(key="img1", title="Sicherung A", disk="KAPUTT", disk_bytes=10**11, disk_serial="s", started=0, bytes=10**11, target="Sicherung", part=again[1].parts[0], complete=True)]
a.title_text = ""; a.choice.pop("backup", None); a.go("backup"); settle(); assert "Sicherung A" in texts(a)
press(a, "Sicherung A"); settle(); assert a.choice["backup"]["backup"]["key"] == "img1"; assert not [w for w in tree(a) if w.click and "ZIEL" in texts(w) and w.on]
[w for w in tree(a) if w.click and "NEU" in texts(w)][-1].click(a); settle(); asked = []; a.confirm = lambda *k: asked.append(k[0].name) or True; a.title_text = "4712"
press(a, "Zurückspielen …"); assert asked == ["NEU"] and a.task.kind == "backup" and a.task.args[2].name == "NEU"; a.task.finish("done", "ok"); settle(); press(a, "Fertig"); a.go("home"); settle()
# resetting a local Windows password
core.Password = tool("password"); core.windows_accounts = lambda d: ("/dev/sda1", [dict(name="Max", admin=True, disabled=False)])
a.title_text = ""; a.choice.pop("password", None); a.go("password"); settle(); press(a, "NEU"); settle(); assert "Max" in texts(a)
pw = lambda: [w for w in tree(a) if w.click and "Passwort zurücksetzen …" in texts(w)][-1]; press(a, "Max"); settle(); assert not pw().on
press(a, "Der Kunde ist mit dem Zurücksetzen einverstanden"); settle(); assert pw().on
a.title_text = "4713"; Dialog.answers = [2]; pw().click(a); assert a.task.kind == "password" and a.task.args[2] == "Max"; a.task.finish("done", "ok"); settle(); press(a, "Fertig"); a.go("home"); settle()
print("Oberfläche der Werkzeuge: alle Prüfungen bestanden")
