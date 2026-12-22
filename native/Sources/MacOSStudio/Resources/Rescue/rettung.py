#!/usr/bin/env python3
"""OS Studio Rettung – full-screen program of the rescue stick: choose disk, choose target, rescue."""
import os, sys, threading, time, traceback
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rettung_core as core
import gi
gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GLib, Gtk, Pango

CSS = b"""
* { font-family: "Adwaita Sans", "DejaVu Sans", sans-serif; }
window, .page { background: #1c1c1e; color: #f2f2f7; }
label { color: #f2f2f7; }
.bar { background: #242426; padding: 14px 28px; border-bottom: 1px solid #3a3a3c; }
.brand { font-size: 20px; font-weight: 800; }
.h1 { font-size: 32px; font-weight: 800; }
.sub, .dim { color: #a1a1a8; }
.sub { font-size: 16px; }
.name { font-size: 18px; font-weight: 700; }
.card { background: #2c2c2e; background-image: none; border: 2px solid #3a3a3c; border-radius: 16px; padding: 18px; box-shadow: none; }
button.card:hover { background: #343437; }
button.card.on { border-color: #0a84ff; background: #1d3557; }
.badge { border-radius: 10px; padding: 3px 11px; font-weight: 700; font-size: 13px; }
.good { background: #1d4429; color: #6be38b; } .warning { background: #4d3a12; color: #ffc857; }
.bad { background: #55211f; color: #ff8a80; } .unknown { background: #3a3a3c; color: #d1d1d6; }
.note { background: #4d3a12; border-radius: 12px; padding: 12px 16px; }
.note label { color: #ffd98a; }
button.go { background: #0a84ff; background-image: none; border: none; border-radius: 12px; padding: 14px 30px; box-shadow: none; }
button.go label { color: white; font-size: 18px; font-weight: 700; }
button.go:disabled { background: #3a3a3c; } button.go:disabled label { color: #8e8e93; }
button.plain { background: #3a3a3c; background-image: none; border: none; border-radius: 12px; padding: 10px 18px; box-shadow: none; }
button.plain:hover { background: #48484a; }
entry { background: #2c2c2e; color: #f2f2f7; border: 2px solid #3a3a3c; border-radius: 12px; padding: 10px 14px; font-size: 17px; }
.percent { font-size: 84px; font-weight: 800; color: #0a84ff; }
.percent.done { color: #30d158; } .percent.failed { color: #ff453a; }
progressbar trough { min-height: 20px; border-radius: 10px; background: #3a3a3c; border: none; }
progressbar progress { min-height: 20px; border-radius: 10px; background: linear-gradient(to right, #0a84ff, #64d2ff); border: none; }
progressbar.done progress { background: #30d158; } progressbar.failed progress { background: #ff453a; }
.big { font-size: 24px; font-weight: 700; }
"""


def label(text, *classes, wrap=False, xalign=0.0):
    w = Gtk.Label(label=text, xalign=xalign)
    if wrap: w.set_line_wrap(True); w.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR); w.set_max_width_chars(90)
    for c in classes: w.get_style_context().add_class(c)
    return w


def button(text, action, style="plain", child=None):
    b = Gtk.Button()
    b.add(child or Gtk.Label(label=text))
    b.get_style_context().add_class(style)
    b.connect("clicked", lambda *_: action())
    return b


def column(spacing=12): return Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=spacing)
def row(spacing=12): return Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=spacing)


class App(Gtk.Window):
    def __init__(self):
        super().__init__(title="OS Studio Rettung")
        provider = Gtk.CssProvider(); provider.load_from_data(CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.disks, self.health = [], {}
        self.source = self.target = self.mode = self.job = self.resume = None
        self.title_text = ""
        self.search = 0
        outer = column(0); self.add(outer)
        bar = row(12); bar.get_style_context().add_class("bar")
        bar.pack_start(label("OS Studio Rettung", "brand"), False, False, 0)
        bar.pack_end(button("Ausschalten", self.power_off), False, False, 0)
        bar.pack_end(button("Neu starten", lambda *_: self.power_off(restart=True)), False, False, 0)
        bar.pack_end(button("WLAN …", self.wifi), False, False, 0)
        self.link = label("", "badge", "unknown"); self.link.set_valign(Gtk.Align.CENTER)
        bar.pack_end(self.link, False, False, 8)
        outer.pack_start(bar, False, False, 0)
        scroll = Gtk.ScrolledWindow(); scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.page = column(18); self.page.set_border_width(36); self.page.get_style_context().add_class("page")
        scroll.add(self.page); outer.pack_start(scroll, True, True, 0)
        access = core.Reporter.load(os.path.dirname(os.path.abspath(__file__)))
        self.reporter = core.Reporter(access, lambda ok, text: GLib.idle_add(self.show_link, ok, text)) if access else None
        if self.reporter: self.show_link(None, "Verbindung wird aufgebaut …"); self.reporter.on_sent = self.sent; self.reporter.start()
        else: self.show_link(None, "Ohne Werkstatt-Datenbank")
        self.connect("delete-event", lambda *_: self.job is not None and self.job.active)
        self.connect("destroy", Gtk.main_quit)
        self.set_default_size(1100, 760); self.fullscreen(); self.show_all()
        self.find_disks()

    # helpers
    def show_link(self, ok, text):
        self.link.set_text(text); c = self.link.get_style_context()
        for x in ("good", "warning", "unknown"): c.remove_class(x)
        c.add_class("unknown" if ok is None else "good" if ok else "warning")
    def clear(self):
        for w in self.page.get_children(): w.destroy()
    def work(self, action, done):
        """Slow work outside the window's thread; `done(result, error)` runs in the window."""
        def go():
            try: result, error = action(), None
            except Exception as e: traceback.print_exc(); result, error = None, str(e) or type(e).__name__
            GLib.idle_add(lambda: (done(result, error), False)[1])
        threading.Thread(target=go, daemon=True).start()
    def message(self, text, kind=Gtk.MessageType.WARNING):
        d = Gtk.MessageDialog(transient_for=self, modal=True, message_type=kind, buttons=Gtk.ButtonsType.OK, text=text); d.run(); d.destroy()
    def ask(self, text, yes):
        d = Gtk.MessageDialog(transient_for=self, modal=True, message_type=Gtk.MessageType.QUESTION, text=text)
        d.add_button("Nein", Gtk.ResponseType.NO); d.add_button(yes, Gtk.ResponseType.YES)
        answer = d.run(); d.destroy(); return answer == Gtk.ResponseType.YES
    def waiting(self, text):
        self.clear(); box = column(16); box.set_valign(Gtk.Align.CENTER)
        s = Gtk.Spinner(); s.set_size_request(56, 56); s.start()
        box.pack_start(s, False, False, 0); box.pack_start(label(text, "sub", xalign=0.5), False, False, 0)
        self.page.pack_start(box, True, True, 0); self.page.show_all()

    # 1 – source
    def find_disks(self):
        self.source = self.target = None
        self.waiting("Festplatten werden gesucht …")
        self.work(core.disks, self.show_disks)
    def show_disks(self, disks, error):
        if disks is not None: self.disks = disks
        self.clear(); p = self.page
        p.pack_start(label("Welche Festplatte soll gerettet werden?", "h1"), False, False, 0)
        p.pack_start(label("Von dieser Festplatte wird nur gelesen. Es wird nichts gelöscht oder verändert.", "sub"), False, False, 0)
        if error: p.pack_start(self.note(error), False, False, 0)
        if not self.disks and not error: p.pack_start(self.note("Keine Festplatte gefunden. Bitte anschließen und neu suchen. Macs mit Apple-Chip werden nicht unterstützt."), False, False, 0)
        self.search += 1; search = self.search
        for d in self.disks:
            badge = label("Zustand wird geprüft …", "badge", "unknown"); detail = label("", "dim", wrap=True)
            p.pack_start(self.disk_card(d, badge, detail, lambda d=d: self.choose_source(d)), False, False, 0)
            def shown(result, error, d=d, badge=badge, detail=detail):
                self.health[d.path] = result or ("unknown", "Zustand nicht lesbar")
                if search == self.search and badge.get_parent(): self.set_health(badge, detail, d)
            self.work(lambda d=d: core.health(d), shown)
        foot = row(); foot.pack_start(button("Neu suchen", self.find_disks), False, False, 0)
        p.pack_start(foot, False, False, 0); p.show_all()
    def set_health(self, badge, detail, d):
        level, text = self.health.get(d.path, ("unknown", ""))
        c = badge.get_style_context(); c.remove_class("unknown"); c.add_class(level)
        badge.set_text({"good": "In Ordnung", "warning": "Auffällig", "bad": "Defekt", "unknown": "Zustand unbekannt"}[level]); detail.set_text(text)
    def disk_card(self, d, badge, detail, action):
        box = column(5); top = row()
        top.pack_start(label(d.name, "name"), False, False, 0); top.pack_start(badge, False, False, 0); box.pack_start(top, False, False, 0)
        names = ", ".join(x.label for x in d.parts if x.label and x.label != "EFI")
        facts = [core.size(d.bytes), "USB" if d.usb else "eingebaut", d.kind and d.kind + "-Festplatte", names]
        box.pack_start(label(" · ".join(x for x in facts if x), "dim"), False, False, 0); box.pack_start(detail, False, False, 0)
        return button("", action, "card", box)
    def note(self, text):
        box = Gtk.Box(); box.get_style_context().add_class("note"); box.pack_start(label(text, wrap=True), True, True, 0); return box

    # 2 – target and kind
    def choose_source(self, d):
        self.source = d; self.target = self.resume = None
        self.mode = "image"
        self.show_target()
    def show_target(self):
        self.clear(); p = self.page; d = self.source
        p.pack_start(label("Wohin sollen die Daten?", "h1"), False, False, 0)
        p.pack_start(label(f"Gerettet wird: {d.name}, {core.size(d.bytes)}", "sub"), False, False, 0)
        usable, hints = core.targets(self.disks, d)
        self.cards = []
        for t in usable:
            box = column(4); box.pack_start(label(t.label or t.disk.name, "name"), False, False, 0)
            box.pack_start(label(f"{t.disk.name} · {core.size(t.bytes)} · {core.WRITABLE[t.fstype]}", "dim"), False, False, 0)
            b = button("", lambda t=t: self.pick_target(t), "card", box); self.cards.append((t, b)); p.pack_start(b, False, False, 0)
        if not usable: p.pack_start(self.note("Bitte eine Zielfestplatte im Format ExFAT anschließen, die größer ist als die kaputte, und neu suchen."), False, False, 0)
        for h in hints: p.pack_start(label(h, "dim", wrap=True), False, False, 0)
        p.pack_start(label("Was soll gerettet werden?", "big"), False, False, 6)
        kinds = row(14); kinds.set_homogeneous(True); self.kinds = {}
        files = bool(d.readable_parts)
        for mode, name, text in (("image", "Ganze Festplatte", "Empfohlen, auch bei Defekten. Es entsteht ein Abbild, das du am Mac öffnest."),
                                 ("files", "Nur Dateien", "Schneller, für lesbare Festplatten." if files else "Hier nicht möglich (APFS, verschlüsselt oder beschädigt).")):
            box = column(4); box.pack_start(label(name, "name"), False, False, 0); box.pack_start(label(text, "dim", wrap=True), False, False, 0)
            b = button("", lambda m=mode: self.pick_mode(m), "card", box); b.set_sensitive(mode == "image" or files)
            self.kinds[mode] = b; kinds.pack_start(b, True, True, 0)
        p.pack_start(kinds, False, False, 0)
        p.pack_start(label("Auftragsnummer oder Name", "big"), False, False, 6)
        self.entry = Gtk.Entry(); self.entry.set_max_length(60); self.entry.set_text(self.title_text); self.entry.set_placeholder_text("z. B. 4711"); p.pack_start(self.entry, False, False, 0)
        foot = row(); foot.pack_start(button("Zurück", self.find_disks), False, False, 0); foot.pack_start(button("Neu suchen", self.rescan), False, False, 0)
        self.go = button("Rettung starten", self.start, "go"); foot.pack_end(self.go, False, False, 0)
        p.pack_start(foot, False, False, 12)
        self.pick_mode(self.mode)
        if len(usable) == 1: self.pick_target(usable[0])
        else: self.go.set_sensitive(False)
        p.show_all()
    def rescan(self):
        self.title_text = self.entry.get_text(); path, serial = self.source.path, self.source.serial
        self.waiting("Festplatten werden gesucht …")
        def done(disks, error):
            self.disks = disks or []
            same = [d for d in self.disks if d.path == path and d.serial == serial]
            if same: self.source = same[0]; self.target = None; self.show_target()
            else: self.show_disks(self.disks, error or "Die gewählte Festplatte ist nicht mehr verbunden.")
        self.work(core.disks, done)
    def mark(self, b, on): c = b.get_style_context(); (c.add_class if on else c.remove_class)("on")
    def pick_target(self, t):
        self.target = t; self.go.set_sensitive(True)
        for other, b in self.cards: self.mark(b, other is t)
    def pick_mode(self, mode):
        self.mode = mode
        for m, b in self.kinds.items(): self.mark(b, m == mode)

    def start(self):
        title = self.title_text = self.entry.get_text().strip()
        if not title: self.message("Bitte eine Auftragsnummer oder einen Namen eingeben, damit du die Rettung in OS Studio wiederfindest."); return
        d, mode, target = self.source, self.mode, core.Target(self.target)
        self.waiting("Zielfestplatte wird vorbereitet …")
        def prepare():
            target.mount()
            for _, r in core.saved_reports(target.root):         # reports from a rescue without internet
                if self.reporter and not r.get("synced"): self.reporter.push(r, urgent=True)
            return core.resumable(target.root, d) if mode == "image" else None
        def ready(found, error):
            if error: self.show_target(); self.message(error); return
            resume = None
            if found:
                percent = int(found[1].get("progress", 0) * 100)
                if self.ask(f"Auf der Zielfestplatte liegt eine angefangene Rettung dieser Festplatte ({percent} %). Dort weitermachen?", "Weitermachen"): resume = found
            self.job = core.Job(d, target, mode, title, self.changed, self.health.get(d.path, ("unknown", "")), resume)
            self.show_progress(); self.job.start()
        self.work(prepare, ready)

    # 3 – progress
    def show_progress(self):
        self.clear(); p = self.page; r = self.job.report
        self.head = label("Rettung läuft", "h1"); p.pack_start(self.head, False, False, 0)
        p.pack_start(label(f"{r.get('title')} · {self.job.disk.name} → {self.job.target.name}", "sub"), False, False, 0)
        self.percent = label("0 %", "percent"); p.pack_start(self.percent, False, False, 0)
        self.meter = Gtk.ProgressBar(); p.pack_start(self.meter, False, False, 0)
        self.step = label("", "big", wrap=True); p.pack_start(self.step, False, False, 0)
        self.facts = label("", "sub", wrap=True); p.pack_start(self.facts, False, False, 0)
        self.foot = row(); p.pack_start(self.foot, False, False, 16)
        self.pause = button("Anhalten", self.stop); self.foot.pack_start(self.pause, False, False, 0)
        self.ended = False
        p.show_all(); self.update()
    def changed(self, job):
        if self.reporter: self.reporter.push(job.report, urgent=not job.active)
        GLib.idle_add(self.update)
    def sent(self, report):
        """Remember in the saved report that the database has it."""
        job = self.job
        if job and job.report["key"] == report["key"] and not job.active and report["state"] == job.report["state"]:
            job.report["synced"] = True
            if os.path.ismount(job.target.root):
                try: core.write_json(os.path.join(job.folder, core.REPORT), job.report)
                except OSError: pass
    def update(self):
        job = self.job
        if not job or self.ended: return
        # One snapshot: the job thread may finish while this runs.
        r = dict(job.report); active = r["state"] == "running"; share = r.get("progress", 0)
        self.percent.set_text(f"{int(share * 100)} %"); self.meter.set_fraction(min(1, share))
        self.step.set_text(job.step if active else r.get("message", ""))
        facts = [f"{core.size(r.get('rescued_bytes'))} gerettet"]
        if r.get("bad_bytes"): facts.append(f"{core.size(r['bad_bytes'])} nicht lesbar")
        if active and job.speed > 1:
            facts.append(f"{core.size(job.speed)}/s")
            if job.mode == "image" and share < 0.98: facts.append("noch " + core.duration((job.disk.bytes - r["rescued_bytes"] - r["bad_bytes"]) / job.speed))
        self.facts.set_text(" · ".join(facts))
        if active: return
        self.ended = True
        state = r["state"]; self.head.set_text({"done": "Fertig", "paused": "Angehalten"}.get(state, "Nicht abgeschlossen"))
        for w in (self.percent, self.meter):
            if state in ("done", "failed"): w.get_style_context().add_class(state)
        self.pause.destroy()
        busy = label("Zielfestplatte wird ausgeworfen …", "sub"); self.foot.pack_start(busy, False, False, 0); self.foot.show_all()
        def out(ok, error):
            busy.set_text("Die Zielfestplatte kann jetzt abgezogen werden." if ok else "Zielfestplatte nicht abziehen, sondern zuerst ausschalten.")
            self.foot.pack_end(button("Nächste Festplatte", self.next, "go"), False, False, 0); self.foot.show_all()
        def eject():
            for _ in range(20):                                  # let the database confirm first, so the saved report knows it
                if not self.reporter or job.report.get("synced"): break
                time.sleep(0.5)
            return job.target.unmount()
        self.work(eject, out)
    def stop(self):
        if self.ask("Rettung anhalten? Du kannst sie später mit derselben Zielfestplatte fortsetzen." if self.job.mode == "image" else "Kopieren anhalten?", "Anhalten"):
            self.pause.set_sensitive(False); self.step.set_text("Wird angehalten …"); self.job.stop()
    def next(self): self.job = None; self.title_text = ""; self.find_disks()

    # bar
    def power_off(self, *_, restart=False):
        verb = "neu starten" if restart else "ausschalten"
        running = self.job is not None and self.job.active
        if not self.ask(f"Es läuft noch eine Rettung. Anhalten und {verb}?" if running else f"Rechner {verb}?", verb[0].upper() + verb[1:]): return
        job = self.job
        def end():
            if running:
                job.stop()
                while job.active: time.sleep(0.5)
            if job: job.target.unmount()
            deadline = time.monotonic() + 8
            while self.reporter and self.reporter.pending and time.monotonic() < deadline: time.sleep(0.3)
            core.run("sync", timeout=120); core.run("systemctl", "reboot" if restart else "poweroff", "--force")     # everything is saved and unmounted, do not wait for the desktop
        self.waiting("Wird neu gestartet …" if restart else "Wird ausgeschaltet …"); self.work(end, lambda *_: None)
    def wifi(self):
        d = Gtk.Dialog(title="WLAN", transient_for=self, modal=True); d.add_button("Schließen", Gtk.ResponseType.CLOSE); d.set_default_size(520, 440)
        box = d.get_content_area(); box.set_spacing(12); box.set_border_width(18)
        info = label("WLAN wird gesucht …", wrap=True); names = Gtk.ComboBoxText(); password = Gtk.Entry()
        password.set_visibility(False); password.set_placeholder_text("WLAN-Passwort")
        show = Gtk.CheckButton(label="Passwort anzeigen"); show.connect("toggled", lambda c: password.set_visibility(c.get_active()))
        def connect():
            name = names.get_active_text()
            if not name: return
            go.set_sensitive(False); info.set_text("Wird verbunden …")
            def done(_, error):
                if not d.get_visible(): return
                go.set_sensitive(True); info.set_text(error or f"Mit „{name}“ verbunden.")
                if not error and self.reporter: self.reporter.wake.set()
            secret = password.get_text(); self.work(lambda: core.wifi_connect(name, secret), done)
        go = button("Verbinden", connect, "go"); go.set_sensitive(False)
        for w in (info, names, password, show, go): box.pack_start(w, False, False, 0)
        def found(nets, error):
            if not d.get_visible(): return
            info.set_text(error or ("WLAN auswählen:" if nets else "Kein WLAN gefunden. Ein Netzwerkkabel oder ein iPhone per USB geht auch."))
            for n, _, _ in nets or []: names.append_text(n)
            if nets: names.set_active(0); go.set_sensitive(True)
        d.show_all(); self.work(core.wifi_networks, found); d.run(); d.destroy()


if __name__ == "__main__":
    for cmd in (("xset", "s", "off"), ("xset", "-dpms"), ("timedatectl", "set-ntp", "true")): core.run(*cmd, timeout=15)
    Gtk.Settings.get_default().set_property("gtk-application-prefer-dark-theme", True)
    App(); Gtk.main()
