#!/usr/bin/env python3
"""OSStudio Revive – full-screen program of the rescue stick. Setup assistant, then: choose disk, choose target, rescue."""
import os, re, sys, tempfile, threading, time, traceback
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import rettung_core as core
import gi
gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GdkPixbuf, GLib, Gtk, Pango

# Same look as OS Studio on the Mac: grey window, plain cards with a thin outline, blue symbols on a tinted square.
COLORS = {
    "dark": dict(window="#323232", bar="#3a3b3c", card="#1e2224", hover="#282d30", line="#3c4144", text="#eeeeef", dim="#a3a5a8", field="#303437", plain="#54575a", plainhover="#616467", dock="#383838", dockline="#525252",
                 accent="#2f86ff", green="#30d158", orange="#ff9f0a", red="#ff5a50"),
    "light": dict(window="#ececec", bar="#f3f3f3", card="#ffffff", hover="#f6f8fc", line="#dadadc", text="#1d1d1f", dim="#65656a", field="#ffffff", plain="#ffffff", plainhover="#f3f3f5", dock="#f8f8f8", dockline="#d2d2d4",
                  accent="#0a72f0", green="#1f8f3d", orange="#b25e00", red="#d70015"),
}
# Symbols: plain lines, 24 × 24.
GLYPHS = {
    "home": '<path d="M4 11l8-7 8 7v8a1 1 0 0 1-1 1h-4v-6H9v6H5a1 1 0 0 1-1-1z"/>',
    "rescue": '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="3.8"/><path d="M5.7 5.7l3.6 3.6M14.7 14.7l3.6 3.6M18.3 5.7l-3.6 3.6M9.3 14.7l-3.6 3.6"/>',
    "undelete": '<path d="M5 7h14M9 7V4.5h6V7M7 7l.9 13h8.2L17 7M12 17v-6M9.6 13.2l2.4-2.4 2.4 2.4"/>',
    "clone": '<rect x="4" y="3.5" width="11" height="13" rx="2.4"/><path d="M9 20.5h8.6a2.4 2.4 0 0 0 2.4-2.4V8.5"/>',
    "erase": '<path d="M6 10V5.2A1.7 1.7 0 0 1 7.7 3.5h8.6A1.7 1.7 0 0 1 18 5.2V10M3 12.5h18M7 16v4.5M12 16v4.5M17 16v4.5"/>',
    "test": '<path d="M2.5 12.5H7l2.6-7 4.6 13 2.6-6h4.7"/>',
    "stress": '<path d="M4.2 18.5a9.3 9.3 0 1 1 15.6 0M12 14l4-5"/><circle cx="12" cy="14" r="1.6"/><path d="M5.8 13h1.6M16.6 13h1.6M12 6.8v1.6"/>',
    "restore": '<path d="M4 5.5h16v10.5H4zM9 20h6M12 16v4M12 7.5v5M9.8 10.4l2.2 2.2 2.2-2.2"/>',
    "virus": '<path d="M12 3l7.5 2.8v5.7c0 4.6-3.1 7.9-7.5 9.5-4.4-1.6-7.5-4.9-7.5-9.5V5.8zM8.8 12l2.3 2.3 4.2-4.3"/>',
    "windows": '<path d="M4 4h7v7H4zM13.5 4h7v7h-7zM4 13.5h7v7H4zM13.5 13.5h7v7h-7z" fill="#fff" stroke="none"/>',
    "profile": '<rect x="2.8" y="4.8" width="18.4" height="14.4" rx="2.6"/><circle cx="8.3" cy="10.5" r="2"/><path d="M5.5 15.8c.5-1.6 1.5-2.3 2.8-2.3s2.3.7 2.8 2.3M14 10h4M14 14h4"/>',
    "intake": '<rect x="5" y="4.5" width="14" height="16" rx="2.2"/><path d="M9 4.5V3h6v1.5M8.6 12l2.2 2.2 4.4-4.4"/>',
    "backup": '<rect x="3" y="5.5" width="18" height="13" rx="2.6"/><path d="M12 7.5v6M9.3 10.8l2.7 2.7 2.7-2.7M16.5 16h1.5"/>',
    "password": '<circle cx="8" cy="12" r="4.3"/><path d="M12.3 12H21M18 12v3M21 12v2.6"/><circle cx="8" cy="12" r="1.1" fill="#fff" stroke="none"/>',
    "saved": '<path d="M3 4.5h18v4H3zM4.5 8.5V19a1 1 0 0 0 1 1h13a1 1 0 0 0 1-1V8.5M10 12.5h4"/>',
    "disk": '<rect x="3" y="5.5" width="18" height="13" rx="2.6"/><path d="M3 13.5h18M16.5 16h1.5"/>',
    "wifi": '<path d="M2.5 9.3a14 14 0 0 1 19 0M5.7 12.7a9.4 9.4 0 0 1 12.6 0M8.9 16a4.8 4.8 0 0 1 6.2 0"/><circle cx="12" cy="19.3" r=".8" fill="#fff"/>',
    "settings": '<path d="M3.5 7.5h9M18.5 7.5h2M3.5 16.5h2M11.5 16.5h9"/><circle cx="15.5" cy="7.5" r="2.7"/><circle cx="8.5" cy="16.5" r="2.7"/>',
    "restart": '<path d="M19.5 12a7.5 7.5 0 1 1-2.3-5.4M19.7 3.3v4.2h-4.2"/>',
    "power": '<path d="M12 3v8.5M6.8 6.6a7.5 7.5 0 1 0 10.4 0"/>',
}
# section: (name, colour, what it does)
APPS = {"home": ("Übersicht", "accent", ""), "rescue": ("Festplatte retten", "accent", "Daten von kaputten Festplatten holen"), "undelete": ("Gelöschte Dateien", "accent", "Auch von Speicherkarten und USB-Sticks"),
        "clone": ("Platte klonen", "accent", "Alte Festplatte direkt auf eine neue kopieren"), "erase": ("Sicher löschen", "red", "Vor Verkauf oder Entsorgung, mit Nachweis"),
        "restore": ("Daten zurückspielen", "accent", "Gerettete Dateien auf den neuen Rechner"), "backup": ("Abbild zurückspielen", "accent", "Eine Sicherung als Ganzes auf eine Festplatte zurückspielen"), "stress": ("Belastungstest", "accent", "Über Stunden, bei seltenen Abstürzen"),
        "test": ("Hardware-Test", "accent", "Speicher, Festplatte, Akku, Tastatur, Bild, Ton"), "virus": ("Virenscan", "accent", "Prüfen, ohne Windows zu starten"), "windows": ("Windows-Hilfe", "accent", "Startprobleme finden und beheben"), "password": ("Windows-Passwort", "accent", "Passwort eines lokalen Windows-Kontos zurücksetzen"),
        "profile": ("Geräte-Steckbrief", "accent", "Modell, Seriennummer und Ausstattung"), "intake": ("Annahme-Check", "accent", "Steckbrief, Schnelltest und Zustand bei der Annahme"), "wifi": ("Internet", "accent", ""), "settings": ("Einstellungen", "accent", "Bildschirm, Größe, Tastatur und Aussehen"), "saved": ("Frühere Rettungen", "accent", "Ansehen, zurückspielen oder löschen"), "assistant": ("Einrichtung", "accent", "")}
KEYS = [[(9, "esc", 2)] + [(66 + i, f"F{i}", 2) for i in range(1, 11)] + [(95, "F11", 2), (96, "F12", 2)],
        [(49, "^", 2)] + [(9 + i, str(i % 10), 2) for i in range(1, 11)] + [(20, "ß", 2), (21, "´", 2), (22, "⌫", 4)],
        [(23, "Tab", 3)] + [(24 + i, c, 2) for i, c in enumerate("QWERTZUIOPÜ+")] + [(36, "Enter", 3)],
        [(66, "Fest", 4)] + [(38 + i, c, 2) for i, c in enumerate("ASDFGHJKLÖÄ")] + [(51, "#", 2)],
        [(50, "⇧", 3), (94, "<", 2)] + [(52 + i, c, 2) for i, c in enumerate("YXCVBNM,.-")] + [(62, "⇧", 5)],
        [(37, "Strg", 3), (133, "Win", 2), (64, "Alt", 2), (65, "Leertaste", 11), (108, "AltGr", 2), (105, "Strg", 2), (113, "←", 2), (111, "↑", 2), (116, "↓", 2), (114, "→", 2)]]
CSS = """
* { font-family: "Adwaita Sans", "DejaVu Sans", sans-serif; font-size: 14px; -gtk-icon-shadow: none; -gtk-icon-effect: none; text-shadow: none; }
window { background-color: @window; color: @text; }
.boot { background-size: cover; background-position: center; }
.page, viewport, scrolledwindow { background: transparent; color: @text; }
label { color: @text; }
.h1 { font-size: 28px; font-weight: 700; letter-spacing: -0.4px; } .h2 { font-size: 15px; font-weight: 700; } .brand { font-size: 34px; font-weight: 700; }
.sub { font-size: 14px; color: @dim; } .dim { font-size: 13px; color: @dim; } .name { font-size: 14px; font-weight: 600; } .section { font-size: 15px; font-weight: 700; } .value { font-size: 20px; font-weight: 700; } .clock { font-size: 28px; font-weight: 300; }
.percent { font-size: 24px; font-weight: 700; } .percent.large { font-size: 40px; } .percent.done { color: @green; } .percent.failed { color: @red; }
.warntext { color: @orange; font-size: 13px; } .chevron { color: alpha(@dim, .8); } .ticked { color: @accent; }

.topbar { background: @bar; border-bottom: 1px solid alpha(black, .16); padding: 7px 16px; } .topbar label { font-size: 13px; color: @dim; } .topbar .appname { font-weight: 700; color: @text; }
.lamp { border-radius: 999px; background: @dim; } .lamp.good { background: @green; } .lamp.warning { background: @orange; }
.licence { font-size: 10px; font-weight: 500; color: alpha(@dim, .8); }
.dock { background: @dock; border: 1px solid @dockline; border-radius: 24px; padding: 2px 12px 4px 12px; box-shadow: 0 4px 14px alpha(black, .16); } .dockline { background: @dockline; }
.docklabel { background: black; border-radius: 8px; padding: 5px 13px; } .docklabel { color: white; font-weight: 700; font-size: 13px; }
.dockbadge { background: #7a7a80; border-radius: 999px; padding: 0 5px; font-size: 9.5px; font-weight: 700; color: white; }
.point { background: @accent; border-radius: 999px; } .point.off { background: transparent; }

button { background-image: none; box-shadow: none; border: none; outline: none; -gtk-outline-radius: 7px; }
button:focus { outline: 2px solid alpha(@accent, .55); outline-offset: -2px; }
button.dockitem { background: transparent; border-radius: 11px; padding: 7px; transition: background 120ms ease-out; } button.dockitem:hover { background: alpha(@accent, .16); } button.dockitem.on { background: @accent; }
button.go { background: @accent; border-radius: 7px; padding: 8px 18px; min-height: 22px; } button.go label, button.go image { color: white; font-weight: 600; } button.go:hover { background: shade(@accent, 1.08); } button.go:active { background: shade(@accent, .88); }
button.go:disabled { background: alpha(@accent, .15); } button.go:disabled label, button.go:disabled image { color: alpha(@accent, .75); }
button.plain { background: @plain; border: 1px solid alpha(@text, .10); border-radius: 7px; padding: 7px 15px; min-height: 22px; } button.plain:hover { background: @plainhover; } button.plain label { font-weight: 500; }
button.stop { background: @red; border-radius: 7px; padding: 8px 18px; min-height: 22px; } button.stop label, button.stop image { color: white; font-weight: 600; } button.stop:disabled { background: alpha(@red, .32); } button.stop:disabled label, button.stop:disabled image { color: alpha(white, .55); }
button.icon { background: transparent; border-radius: 7px; padding: 5px; } button.icon image { color: @accent; } button.icon:hover { background: alpha(@accent, .12); }
button.chip { background: @card; border: 1px solid @line; border-radius: 999px; padding: 5px 14px; } button.chip label { font-weight: 600; } button.chip.on { background: @accent; border-color: @accent; } button.chip.on label { color: white; }

.card { background: @card; border: 1px solid @line; border-radius: 14px; padding: 16px; }
button.card { padding: 14px; } button.card:hover { background: @hover; } button.card:disabled { opacity: .5; }
.card.active { background: mix(@card, @accent, .13); border-color: alpha(@accent, .30); } .card.finished { background: mix(@card, @green, .13); border-color: alpha(@green, .32); } .card.broken { background: mix(@card, @red, .12); border-color: alpha(@red, .32); }
.pill { background: alpha(@dim, .16); color: @dim; border-radius: 999px; padding: 3px 11px; font-size: 12px; font-weight: 700; } .pill.active { background: alpha(@accent, .18); color: @accent; } .pill.done { background: alpha(@green, .16); color: @green; }
.hero1 { border-radius: 10px; background: linear-gradient(to bottom right, alpha(#ff9500, .22), alpha(#ff2d55, .16), alpha(#af52de, .24)); } .hero1 image { color: @text; } .hero2 { border-radius: 10px; background: alpha(@accent, .13); }
button.item { background: alpha(@text, .035); border: 1px solid transparent; border-radius: 10px; padding: 9px 10px; } button.item:hover { background: alpha(@text, .06); } button.item.on { background: alpha(@accent, .18); border-color: alpha(@accent, .75); } button.item:disabled { opacity: .5; }
button.option { background: transparent; border-radius: 8px; padding: 6px 4px; } button.option:hover { background: alpha(@text, .06); }
.line { padding: 8px 0; border-bottom: 1px solid alpha(@text, .09); } .line:last-child { border-bottom-color: transparent; }
.badge { border-radius: 999px; padding: 3px 10px; font-weight: 700; font-size: 11px; } .good { background: alpha(@green, .16); color: @green; } .warning { background: alpha(@orange, .16); color: @orange; } .bad { background: alpha(@red, .16); color: @red; } .unknown { background: alpha(@dim, .16); color: @dim; }
.note { background: alpha(@orange, .10); border: 1px solid alpha(@orange, .26); border-radius: 14px; padding: 13px 16px; } .note image { color: @orange; }
.tile { border-radius: 9px; } .tile.big { border-radius: 12px; }
.tile-accent { background: alpha(@accent, .13); } .tile-accent image { color: @accent; } .tile-green { background: alpha(@green, .14); } .tile-green image { color: @green; } .tile-orange { background: alpha(@orange, .14); } .tile-orange image { color: @orange; } .tile-red { background: alpha(@red, .14); } .tile-red image { color: @red; }

.sheet { background: @card; border: 1px solid @line; border-radius: 16px; box-shadow: 0 14px 40px alpha(black, .26); }
.side { border-radius: 15px 0 0 15px; padding: 30px 22px; background: mix(@card, @accent, .10); border-right: 1px solid @line; } .side .faint { color: @dim; font-size: 13px; } .side .title { font-size: 20px; font-weight: 700; }
.stage { border-radius: 9px; padding: 8px 10px; } .stage label { font-weight: 600; color: @dim; } .stage.on { background: alpha(@accent, .18); } .stage.on label, .stage.done label { color: @text; }
.stagedot { border-radius: 999px; background: alpha(@dim, .20); } .stagedot image { color: @dim; } .stage.on .stagedot { background: @accent; } .stage.done .stagedot { background: @green; } .stage.on .stagedot image, .stage.done .stagedot image { color: white; }
.track { background: alpha(@text, .12); border-radius: 999px; } .trackfill { background: @accent; border-radius: 999px; }
.key { background: alpha(@text, .10); border-radius: 7px; } .key label { font-size: 12px; font-weight: 700; } button.item.on .key { background: @accent; } button.item.on .key label { color: white; }
.keycap { background: alpha(@text, .08); border: 1px solid alpha(@text, .13); border-radius: 7px; } .keycap label { font-size: 13px; font-weight: 600; } .keycap.hit { background: @green; border-color: @green; } .keycap.hit label { color: white; }
button.paint { border-radius: 0; } .paint-red { background: #ff0000; } .paint-green { background: #00ff00; } .paint-blue { background: #0000ff; } .paint-white { background: #ffffff; } .paint-black { background: #000000; }

entry { background: @field; background-image: none; color: @text; border: 1px solid @line; border-radius: 7px; padding: 8px 11px; min-height: 22px; font-size: 15px; box-shadow: none; caret-color: @accent; } entry:focus { border: 2px solid @accent; padding: 7px 10px; }
.dialog { background: @window; border: none; } .dialog > box { background: transparent; } .veil { background: alpha(black, .45); } .veil.pale { background: alpha(black, .24); }
.pane { background: @window; border: 1px solid alpha(@text, .16); border-radius: 14px; padding: 22px; box-shadow: 0 14px 40px alpha(black, .36); }
.lock { background: @window; }
.stepchip { background: alpha(@accent, .18); border-radius: 999px; padding: 6px 12px; font-weight: 600; } .stepchip label, .stepchip image { color: @accent; font-size: 11.5px; } .stepchip.done { background: alpha(@green, .18); } .stepchip.done label, .stepchip.done image { color: @green; } .stepdash { background: alpha(@green, .5); }
spinner { color: @accent; } progressbar trough { background: alpha(@text, .12); border: none; border-radius: 999px; min-height: 7px; } progressbar progress { background: @accent; border: none; border-radius: 999px; min-height: 7px; } scrollbar { background: transparent; border: none; } scrollbar slider { background: alpha(@dim, .5); border-radius: 9px; min-width: 7px; }
"""


DAYS = ("Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag")
MONTHS = ("Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember")


def label(text, *classes, wrap=False, xalign=0.0, chars=70):
    w = Gtk.Label(label=text, xalign=xalign)
    if wrap: w.set_line_wrap(True); w.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR); w.set_max_width_chars(chars)
    if xalign == 0.5: w.set_justify(Gtk.Justification.CENTER)
    for c in classes: w.get_style_context().add_class(c)
    return w


def column(spacing=12): return Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=spacing)
def row(spacing=12): return Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=spacing)
def mark(w, on, name="on"): c = w.get_style_context(); (c.add_class if on else c.remove_class)(name)


class App(Gtk.Window):
    zoom = 1.0

    def __init__(self):
        super().__init__(title="OSStudio Revive")
        self.settings = core.load_settings(HERE)
        self.provider = Gtk.CssProvider()
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), self.provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        # Pages live in `room`. During remote control it is switched off and covered by `lock`.
        self.over = Gtk.Overlay(); self.add(self.over); self.room = Gtk.Box(); self.over.add(self.room); self.remote = False; self.lock = None; self.asked = None
        self.disks, self.health = [], {}
        self.source = self.target = self.mode = self.job = None
        self.title_text = ""; self.link_state = (None, ""); self.ejected = None; self.badges = {}; self.live = None
        self.link = self.badge = None; self.ended = False; self.progress_visit = 0
        self.mode = "image"; self.search = 0; self.visit = 0; self.asking = False; self.saving = threading.Lock()
        self.crypt, self.folders, self.pick, self.unlock_row = {}, None, None, None       # encrypted areas per disk, folder choice
        self.task, self.choice, self.facts, self.net, self.power, self.keytest, self.painting = None, {}, [], None, None, None, None
        self.power_label = None; self.connect("key-press-event", self.key_pressed); mark(self, True, "boot")
        self.seen, self.preparing = [], False; self.work(lambda: core.known_wifi(HERE), lambda *_: None)
        self.section = "start"; self.page = None; self.half = 460; self.known = False; self.steps_seen = 0; self.wide = False
        core.set_keyboard(self.settings["keyboard"])
        self.screens = core.screens(); self.restore_screen()
        self.apply_look()
        access = core.Reporter.load(HERE); self.kept = core.kept_reports()
        self.reporter = core.Reporter(access, lambda ok, text: GLib.idle_add(self.show_link, ok, text)) if access else None
        if self.reporter: self.show_link(None, "Verbindung wird aufgebaut …"); self.reporter.on_sent = self.sent; self.reporter.update_check = True; self.reporter.on_update = lambda record: GLib.idle_add(lambda: (self.offer_update(record), False)[1]); self.reporter.start(); [self.reporter.push(r) for r in self.kept]; self.work(self.watch_disks, lambda *_: None); core.Remote(self.reporter, lambda: core.overview(self.seen, self.health, self.job, self.crypt, self.task, self.facts), lambda *order: GLib.idle_add(lambda: (self.order(*order), False)[1]), lambda on: GLib.idle_add(lambda: (self.remote_control(on), False)[1])).start()
        else: self.show_link(None, "Ohne Werkstatt-Datenbank")
        self.connect("delete-event", lambda *_: True)              # nothing behind this window
        self.set_default_size(1100, 760); self.fullscreen()
        self.known = self.key() in self.settings["screens"]        # set up on this computer before
        self.start_page(); self.present()
        # The start animation stays on screen until this window is really there.
        GLib.timeout_add(600, lambda: core.run("pkill", "-x", "osstudio-revive") and False)
        GLib.timeout_add(2200, self.after_start)

    # ---------------------------------------------------------------- look and helpers
    def px(self, n): return max(1, round(n * self.zoom))
    def apply_look(self):
        theme = self.settings["theme"]
        self.zoom = self.settings["size"] or core.fitting_size(self.screen_height())
        self.wallpaper(theme); colors = "".join(f"@define-color {k} {v};\n" for k, v in COLORS[theme].items())
        self.provider.load_from_data((colors + re.sub(r"(\d+(?:\.\d+)?)px", lambda m: m[0] if float(m[1]) <= 2 else f"{round(float(m[1]) * self.zoom, 1):g}px", CSS) + (f'\n.boot {{ background-image: url("{self.wall}"); }}' if self.wall else "")).encode())
        s = Gtk.Settings.get_default(); s.set_property("gtk-application-prefer-dark-theme", theme == "dark"); s.set_property("gtk-icon-theme-name", "Adwaita")
        s.set_property("gtk-enable-animations", True)
    def wallpaper(self, theme):
        """Soft light and waves in the colours of OS Studio, drawn once per look and size."""
        mode = self.screens[0]["current"] if self.screens else None; w, h = mode or (1280, 800); path = os.path.join(tempfile.gettempdir(), f"osstudio-{theme}-{w}x{h}.png"); self.wall = path
        if os.path.exists(path): return
        dark = theme == "dark"; base = ("#0f1420", "#181427") if dark else ("#eaf2ff", "#f1eafb"); strong = 1 if dark else .55
        glow = "".join(f'<radialGradient id="g{i}" cx="{x}" cy="{y}" r="{r}"><stop offset="0" stop-color="{c}" stop-opacity="{o * strong}"/><stop offset="1" stop-color="{c}" stop-opacity="0"/></radialGradient>' for i, (x, y, r, c, o) in enumerate(((.1, .0, .62, "#0a84ff", .55), (.95, .12, .5, "#40c8e0", .28), (.88, 1, .66, "#bf5af2", .50), (.3, 1.05, .5, "#ff7a3d", .20))))
        waves = "".join(f'<path d="M0 {y} C {w * .25} {y - a}, {w * .45} {y + a}, {w * .68} {y - a * .3} S {w * .92} {y - a * 1.2}, {w} {y - a * .5} L {w} {h} L 0 {h} Z" fill="url(#w{i})"/>' for i, (y, a) in enumerate(((h * .62, h * .16), (h * .74, h * .13), (h * .87, h * .10))))
        tones = "".join(f'<linearGradient id="w{i}" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{a}" stop-opacity="{.16 * strong}"/><stop offset="1" stop-color="{b}" stop-opacity="{.05 * strong}"/></linearGradient>' for i, (a, b) in enumerate((("#4aa8ff", "#bf5af2"), ("#5b72fb", "#ff5fa2"), ("#64d2ff", "#8a68f8"))))
        svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}"><defs><linearGradient id="b" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{base[0]}"/><stop offset="1" stop-color="{base[1]}"/></linearGradient>{glow}{tones}</defs><rect width="100%" height="100%" fill="url(#b)"/>' + "".join(f'<rect width="100%" height="100%" fill="url(#g{i})"/>' for i in range(4)) + waves + "</svg>"
        try: loader = GdkPixbuf.PixbufLoader(); loader.write(svg.encode()); loader.close(); loader.get_pixbuf().savev(path, "png", [], [])
        except GLib.Error: self.wall = None
    def room_size(self):
        """Width and height for the page. After a change to a smaller resolution the window itself is still as large as its old content."""
        screen = Gdk.Screen.get_default(); found = []
        for mine, whole in ((self.get_allocated_width(), screen.get_width()), (self.get_allocated_height(), screen.get_height())): found.append(min(mine, whole) if mine > 100 and whole > 100 else max(mine, whole))
        return found
    def screen_height(self):
        mode = self.screens[0]["current"] if self.screens else None
        return min(mode) if mode else 800
    def icon(self, name, size=17): i = Gtk.Image.new_from_icon_name(name + "-symbolic", Gtk.IconSize.BUTTON); i.set_pixel_size(self.px(size)); return i
    def ink(self, key="text"): return COLORS[self.settings["theme"]][key]
    def tile(self, name, color="accent", size=38):
        """Tinted square with a symbol. Blue as everywhere in OS Studio; green, orange and red only when they mean something."""
        color = color if color in ("green", "orange", "red") else "accent"; box = Gtk.Box(); i = self.glyph(name, size * .58, self.ink(color)) if name in GLYPHS else self.icon(name, size * 0.5); i.set_halign(Gtk.Align.CENTER); box.pack_start(i, True, True, 0)
        box.set_size_request(self.px(size), self.px(size)); box.set_valign(Gtk.Align.CENTER); mark(box, True, "tile"); mark(box, size >= 44, "big"); mark(box, True, "tile-" + color); return box
    def glyph(self, name, size=22, color="#fff"): return self.drawing(size, size, f'<g fill="none" stroke="{color}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">{GLYPHS[name].replace("#fff", color)}</g>', "0 0 24 24")
    def button(self, text, action, style="plain", child=None, icon=None):
        b = Gtk.Button()
        if child is None and icon: child = row(self.px(8)); child.set_halign(Gtk.Align.CENTER); child.pack_start(self.icon(icon, 15), False, False, 0); child.pack_start(Gtk.Label(label=text), False, False, 0)
        b.add(child or Gtk.Label(label=text)); mark(b, True, style); b.connect("clicked", lambda *_: action()); return b
    def card(self, *children, spacing=12):
        box = column(self.px(spacing)); mark(box, True, "card")
        for c in children: box.pack_start(c, False, False, 0)
        return box
    def titled(self, icon, color, title, detail="", end=None, size=38, chars=36):
        """Icon tile, title and grey text below, like the cards in OS Studio."""
        line = row(self.px(14)); text = column(self.px(3)); text.set_valign(Gtk.Align.CENTER)
        line.pack_start(self.tile(icon, color, size), False, False, 0)
        text.pack_start(title if isinstance(title, Gtk.Widget) else label(title, "name"), False, False, 0)
        if detail: text.pack_start(detail if isinstance(detail, Gtk.Widget) else label(detail, "dim", wrap=True, chars=chars), False, False, 0)
        line.pack_start(text, True, True, 0)
        if end: end.set_valign(Gtk.Align.CENTER); line.pack_end(end, False, False, 0)
        return line
    def note(self, text):
        box = row(self.px(12)); mark(box, True, "note"); box.pack_start(self.icon("dialog-warning", 20), False, False, 0); box.pack_start(label(text, wrap=True), True, True, 0); return box
    def picture(self, size):
        try: return Gtk.Image.new_from_pixbuf(GdkPixbuf.Pixbuf.new_from_file_at_scale(os.path.join(HERE, "logo.png"), self.px(size), self.px(size), True))
        except GLib.Error: return self.icon("drive-harddisk", size)
    def drawing(self, width, height, inside, box=None):
        """Small picture from SVG in design pixels."""
        image, box = Gtk.Image(), box or f"0 0 {width} {height}"
        try: loader = GdkPixbuf.PixbufLoader(); loader.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.px(width)}" height="{self.px(height)}" viewBox="{box}">{inside}</svg>'.encode()); loader.close(); image.set_from_pixbuf(loader.get_pixbuf())
        except GLib.Error: pass
        return image
    def screen_drawing(self, mode, on):
        """A display with the proportions of the resolution."""
        c = COLORS[self.settings["theme"]]; h = 24; w = min(44, h * mode[0] / mode[1]); x = 24 - w / 2; color = c["accent"] if on else c["dim"]
        return self.drawing(48, 36, f'<rect x="{x:.1f}" y="2" width="{w:.1f}" height="{h}" rx="3" fill="{color}" fill-opacity=".22" stroke="{color}" stroke-width="1.8"/><path d="M24 26v5M17 32.5h14" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/>')
    def theme_drawing(self, theme):
        c = COLORS[theme]; tiles = "".join(f'<rect x="{12 + i * 34}" y="22" width="28" height="18" rx="3" fill="{c["card"]}" stroke="{c["line"]}"/><circle cx="{18 + i * 34}" cy="28" r="2.4" fill="{c["accent"]}"/>' for i in range(4))
        return self.drawing(150, 72, f'<rect x=".5" y=".5" width="149" height="71" rx="8" fill="{c["window"]}" stroke="{c["line"]}"/><rect x="12" y="9" width="46" height="6" rx="3" fill="{c["text"]}" fill-opacity=".8"/>{tiles}<rect x="12" y="46" width="130" height="8" rx="3" fill="{c["card"]}" stroke="{c["line"]}"/><rect x="50" y="59" width="50" height="8" rx="4" fill="{c["dock"]}" stroke="{c["line"]}"/><circle cx="58" cy="63" r="2.2" fill="{c["accent"]}"/><circle cx="68" cy="63" r="2.2" fill="{c["accent"]}"/><circle cx="78" cy="63" r="2.2" fill="{c["accent"]}"/>')
    def work(self, action, done):
        """Slow work outside the window's thread; `done(result, error)` runs in the window."""
        def go():
            try: result, error = action(), None
            except Exception as e: traceback.print_exc(); result, error = None, str(e) or type(e).__name__
            GLib.idle_add(lambda: (done(result, error), False)[1])
        threading.Thread(target=go, daemon=True).start()
    def pane(self, title):
        """A dialog in front of the dimmed page. Returns (dialog, box for the content)."""
        d = Gtk.Dialog(transient_for=self, modal=True, title=title); d.set_decorated(False); mark(d, True, "dialog"); w, h = self.get_allocated_width(), self.get_allocated_height(); d.fullscreen()
        over, behind, free = Gtk.Overlay(), Gtk.Image(), Gtk.Layout()      # a Layout asks for no space, so the picture never makes the window wider than the screen
        try:
            shot = Gdk.pixbuf_get_from_window(self.get_window(), 0, 0, w, h)
            behind.set_from_pixbuf(shot)
        except (TypeError, AttributeError, GLib.Error): pass        # then the plain colour of the window stays
        veil = Gtk.Box(); mark(veil, True, "veil"); mark(veil, self.settings["theme"] == "light", "pale"); box = column(self.px(16)); mark(box, True, "pane"); box.set_halign(Gtk.Align.CENTER); box.set_valign(Gtk.Align.CENTER); box.set_size_request(self.px(430), -1)
        free.put(behind, 0, 0); over.add(free); over.add_overlay(veil); over.add_overlay(box); area = d.get_content_area(); area.set_border_width(0); area.set_spacing(0); d.set_border_width(0); area.pack_start(over, True, True, 0); d.get_action_area().set_no_show_all(True); d.get_action_area().hide(); return d, box
    def dialog(self, title, text, buttons, icon="dialog-warning", color="orange", seconds=0, power=False):
        """`buttons`: [(text, answer, style)]; the first one is also the answer for Esc and when the time is up."""
        if self.remote and not power: return buttons[0][1]
        d, box = self.pane(title); box.set_spacing(self.px(22))
        detail = label(text, "sub", wrap=True); detail.set_max_width_chars(46); head = self.titled(icon, color, label(title, "h2", wrap=True), detail, size=52)
        foot = row(self.px(10)); foot.set_halign(Gtk.Align.END)
        for i, (name, _, style) in enumerate(buttons): foot.pack_start(self.button(name, lambda i=i: d.response(i + 1), style), False, False, 0)
        box.pack_start(head, False, False, 0); box.pack_start(foot, False, False, 0); d.show_all(); foot.get_children()[-1].grab_focus()
        left = [seconds]
        def tick():
            if left[0] <= 0: return False
            left[0] -= 1; detail.set_text(text.replace("%s", str(left[0])))
            if left[0] == 0: d.response(1)
            return left[0] > 0
        if seconds: detail.set_text(text.replace("%s", str(seconds))); GLib.timeout_add(1000, tick)
        self.asking = True; self.asked = d; answer = d.run(); left[0] = 0; self.asking = False; self.asked = None; d.destroy()
        return buttons[answer - 1][1] if answer > 0 else buttons[0][1]
    def message(self, title, text=""): self.dialog(title, text, [("OK", None, "go")])
    def ask(self, title, text, yes, power=False, no="Abbrechen"): return self.dialog(title, text, [(no, False, "plain"), (yes, True, "go")], ("restart" if "neu" in title else "power") if power else "dialog-information", "red" if power and "aus" in title else "accent", power=power)

    # ---------------------------------------------------------------- frame: title bar, page, dock – like the window of OS Studio
    def frame(self, dock=True, width=1500, bar=True):
        """Builds the window's skeleton; returns the empty, scrolling page."""
        self.visit += 1; self.badge = None
        for old in self.room.get_children(): old.destroy()
        area = column(0); self.room.pack_start(area, True, True, 0)
        if bar:
            area.pack_start(self.menubar(), False, False, 0)
        scroll = self.scroll = Gtk.ScrolledWindow(); scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        room = Gtk.Box(); mark(room, True, "page"); mark(self, False, "boot"); self.page = column(self.px(18)); self.page.set_border_width(self.px(28))
        full = self.room_size()[0]
        target = min(self.px(width), full); self.wide = target >= self.px(720); self.columns3 = target >= self.px(900); self.half = min(640, int((target / self.zoom - 70) / (2 if self.columns3 else 1)) - 44)
        self.page.set_size_request(target, -1); self.page.set_halign(Gtk.Align.CENTER)
        room.pack_start(self.page, True, True, 0); scroll.add(room); area.pack_start(scroll, True, True, 0)
        self.foot = row(self.px(10)); self.foot.set_size_request(target - 2 * self.px(28), -1); self.foot.set_halign(Gtk.Align.CENTER); self.foot.set_margin_top(self.px(10)); self.foot.set_margin_bottom(self.px(18))
        area.pack_start(self.foot, False, False, 0)
        if dock: area.pack_start(self.dock(), False, False, 0)
        return self.page
    def sheet(self, at):
        """The floating window of the setup assistant: coloured side with the steps, content on the right."""
        self.visit += 1; self.badge = None
        for old in self.room.get_children(): old.destroy()
        full = self.room_size()[0]
        height = self.room_size()[1]
        wide = full >= self.px(900); width = min(self.px(1060), full - self.px(40)); side_width = self.px(270) if wide else 0
        self.wide = width - side_width >= self.px(600); self.columns3 = False
        room = Gtk.Box(); self.room.pack_start(room, True, True, 0); box = row(0); mark(box, True, "sheet"); box.set_halign(Gtk.Align.CENTER); box.set_valign(Gtk.Align.CENTER); box.set_size_request(width, min(self.px(680), height - self.px(40))); room.pack_start(box, True, True, 0)
        if wide:
            side = column(self.px(8)); mark(side, True, "side"); side.set_size_request(side_width, -1); logo = self.picture(76); logo.set_halign(Gtk.Align.START); side.pack_start(logo, False, False, 0)
            title = label("OSStudio Revive", "title"); title.set_margin_top(self.px(10)); side.pack_start(title, False, False, 0); sub = label("In vier Schritten startklar", "faint"); sub.set_margin_bottom(self.px(22)); side.pack_start(sub, False, False, 0)
            for i, (name, icon) in enumerate(zip(self.STEPS, ("video-display", "input-keyboard", "network-wireless", "object-select"))):
                line = row(self.px(12)); mark(line, True, "stage"); mark(line, i == at); mark(line, i < at, "done"); dot = Gtk.Box(); mark(dot, True, "stagedot"); dot.set_size_request(self.px(28), self.px(28)); dot.set_valign(Gtk.Align.CENTER)
                inner = self.icon("object-select" if i < at else icon, 14); inner.set_halign(Gtk.Align.CENTER); dot.pack_start(inner, True, True, 0); line.pack_start(dot, False, False, 0); line.pack_start(label(name), False, False, 0); side.pack_start(line, False, False, 0)
            track = Gtk.Box(); mark(track, True, "track"); track.set_size_request(-1, self.px(4)); fill = Gtk.Box(); mark(fill, True, "trackfill"); fill.set_size_request(round((side_width - 2 * self.px(26)) * (at + 1) / len(self.STEPS)), self.px(4)); track.pack_start(fill, False, False, 0)
            side.pack_end(track, False, False, 0); side.pack_end(label(f"Schritt {at + 1} von {len(self.STEPS)}", "faint"), False, False, 0); box.pack_start(side, False, False, 0)
        right = column(0); box.pack_start(right, True, True, 0); scroll = Gtk.ScrolledWindow(); scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC); inside = Gtk.Box(); mark(inside, True, "page"); mark(self, True, "boot")       # the picture of the start screen stays behind the assistant
        self.page = column(self.px(16)); self.page.set_border_width(self.px(34)); inside.pack_start(self.page, True, True, 0); scroll.add(inside); right.pack_start(scroll, True, True, 0)
        self.foot = row(self.px(10)); self.foot.set_margin_start(self.px(34)); self.foot.set_margin_end(self.px(34)); self.foot.set_margin_top(self.px(12)); self.foot.set_margin_bottom(self.px(26)); right.pack_start(self.foot, False, False, 0)
        return self.page
    def stage_title(self, icon, color, title, text):
        head = label(title, "h1", wrap=True, chars=34); line = self.titled(icon, color, head, label(text, "sub", wrap=True, chars=64), size=58); line.set_margin_bottom(self.px(8)); self.add_all(line)
    def part(self, title, *children):
        """A named group without a frame of its own."""
        box = column(self.px(10)); box.pack_start(label(title, "section"), False, False, 0)
        for c in children: box.pack_start(c, False, False, 0)
        self.add_all(box)
    def shown(self):
        self.over.show(); self.room.show_all()
        if not self.foot.get_children(): self.foot.hide()
        if self.power_label and self.power_label.get_parent(): self.power_label.set_visible(bool(self.power))
        if self.badge: self.badge.set_visible(bool(self.badge.get_text()))
    def dock(self):
        """The floating bar at the bottom of OS Studio: icons in groups, the open page is blue with a small dot."""
        line = row(self.px(3)); mark(line, True, "dock"); self.badge = None; shown = APPS.get(self.section, ("",))[0]; name = label(shown, "docklabel", xalign=0.5); name.set_halign(Gtk.Align.CENTER); name.set_opacity(1 if shown else 0)
        def item(icon, text, color, action, key=None):
            on = key == self.section; box = column(self.px(2)); b = self.button("", action, "dockitem", self.glyph(icon, 25, "#fff" if on else self.ink("accent"))); mark(b, on); b.set_can_focus(False); b.set_margin_top(self.px(6))
            def say(words): name.set_text(words); name.set_opacity(1 if words else 0)
            b.connect("enter-notify-event", lambda *_: say(text)); b.connect("leave-notify-event", lambda *_: say(shown))
            top = Gtk.Overlay(); top.add(b)
            if key == carrier:
                self.badge = label("", "dockbadge"); self.badge.set_halign(Gtk.Align.END); self.badge.set_valign(Gtk.Align.START); top.add_overlay(self.badge); top.set_overlay_pass_through(self.badge, True)
            point = Gtk.Box(); point.set_size_request(self.px(4), self.px(4)); point.set_halign(Gtk.Align.CENTER); mark(point, True, "point"); mark(point, not on, "off")
            box.pack_start(top, False, False, 0); box.pack_start(point, False, False, 0); line.pack_start(box, False, False, 0)
        def gap(): w = Gtk.Box(); w.set_size_request(1, self.px(28)); w.set_valign(Gtk.Align.CENTER); w.set_margin_start(self.px(6)); w.set_margin_end(self.px(6)); mark(w, True, "dockline"); line.pack_start(w, False, False, 0)
        def app(key): name, color, _ = APPS[key]; item(key, name, color, lambda: self.go(key), key)
        carrier = "rescue" if not self.task or self.job and self.job.active else self.task.kind; room = self.room_size()[0]; roomy = room >= self.px(960)
        app("home"); gap()
        for k in ("rescue", "restore", "backup", "undelete", "clone", "erase") if roomy else ("rescue",): app(k)
        gap()
        if roomy: [app(k) for k in ("intake", "test", "stress", "virus", "windows", "password", "profile")]; gap()
        app("wifi"); app("settings"); item("restart", "Neu starten", "grey", lambda: self.power_off(restart=True)); item("power", "Ausschalten", "red", self.power_off)
        middle = column(self.px(8)); middle.pack_start(name, False, False, 0); middle.pack_start(line, False, False, 0); bottom = Gtk.Box(); bottom.set_center_widget(middle); bottom.set_margin_top(self.px(2)); bottom.set_margin_bottom(self.px(12))
        note = label("Licensed by kislab", "licence"); note.set_valign(Gtk.Align.END); note.set_margin_end(self.px(12)); bottom.pack_end(note, False, False, 0)
        self.show_badge(); return bottom
    def show_badge(self):
        """Progress on the dock icon, visible from every page."""
        w = self.badge; now = self.running()
        if self.live and self.live[0] == self.visit: self.live[1]()
        if not w or not w.get_parent(): return
        w.set_text(f"{int(now.report.get('progress', 0) * 100)} %" if now else ""); w.set_visible(bool(w.get_text()))
    def running(self): return next((x for x in (self.job, self.task) if x and x.active), None)
    def menubar(self):
        """Always visible at the top: connection and database, the name, network, battery and time."""
        top = Gtk.Box(); mark(top, True, "topbar"); left, right = row(self.px(8)), row(self.px(16)); top.pack_start(left, False, False, 0); top.set_center_widget(label("OSStudio Revive", "appname")); top.pack_end(right, False, False, 0)
        clock, net, power = label(""), label(""), label(""); lamp = self.lamp = Gtk.Box(); lamp.set_size_request(self.px(8), self.px(8)); lamp.set_valign(Gtk.Align.CENTER); mark(lamp, True, "lamp"); self.link = label("")
        for w in (lamp, self.link): left.pack_start(w, False, False, 0)
        for w in (net, power, clock): right.pack_start(w, False, False, 0)
        self.show_link(*self.link_state); visit = self.visit
        def tick():
            if visit != self.visit: return False
            t = time.localtime(); clock.set_text(f"{DAYS[t.tm_wday][:2]} {t.tm_mday}. {MONTHS[t.tm_mon - 1][:3]}  {time.strftime('%H:%M', t)}")
            net.set_text(self.net if self.net else "Kein Internet" if self.net == "" else ""); power.set_text(f"Akku {self.power} %" if self.power else ""); power.set_visible(bool(self.power)); return True
        self.net_label, self.power_label = net, power; tick(); GLib.timeout_add(5000, tick); return top
    def show_net(self, name):
        self.net = name or ""
        if self.net_label.get_parent(): self.net_label.set_text(self.net or "Kein Internet")
    def fill(self, cards):
        """Cards next to each other down to the dock; below each other on small screens."""
        if self.columns3 and len(cards) > 1:
            line = row(self.px(8) if len(cards) > 2 else self.px(14)); group = Gtk.SizeGroup(mode=Gtk.SizeGroupMode.HORIZONTAL)
            for i, c in enumerate(cards):
                if i and len(cards) > 2: arrow = self.icon("go-next", 13); mark(arrow, True, "chevron"); line.pack_start(arrow, False, False, 0)
                group.add_widget(c); line.pack_start(c, True, True, 0)
            self.page.pack_start(line, True, True, 0)
        else: g = self.grid(cards, 1); self.page.pack_start(g, True, True, 0)
    def add_all(self, *widgets):
        for w in widgets: self.page.pack_start(w, False, False, 0)
    def header(self, title, subtitle):
        box = column(self.px(6)); box.pack_start(label(title, "h1", wrap=True), False, False, 0); box.pack_start(label(subtitle, "sub", wrap=True, chars=100), False, False, 0); return box
    def waiting(self, title, text="", dock=True):
        p = self.frame(dock); box = column(self.px(16)); box.set_valign(Gtk.Align.CENTER); s = Gtk.Spinner(); s.set_size_request(self.px(44), self.px(44)); s.start()
        for w in (s, label(title, "h2", xalign=0.5)) + ((label(text, "sub", xalign=0.5),) if text else ()): box.pack_start(w, False, False, 0)
        p.set_valign(Gtk.Align.CENTER); p.pack_start(box, True, True, 0); self.shown()
    def ring(self, size):
        """Progress ring with the percentage inside, as on “USB erstellen”. Returns (widget, set(share, state))."""
        over = Gtk.Overlay(); picture = Gtk.Image(); over.add(picture); text = label("", "percent", xalign=0.5); mark(text, size > 150, "large"); text.set_halign(Gtk.Align.CENTER); text.set_valign(Gtk.Align.CENTER); over.add_overlay(text); n = self.px(size)
        now = {"at": 0.0, "to": 0.0, "state": "", "moving": False}
        def draw(share, state):
            c = COLORS[self.settings["theme"]]; share = min(1, max(0, share)); r = 50 - 4.5; length = 2 * 3.14159265 * r; color, end = (c["green"], c["green"]) if state == "done" else (c["red"], c["red"]) if state == "failed" else (c["accent"], c["accent"])
            arc = f'<circle cx="50" cy="50" r="{r}" fill="none" stroke="url(#run)" stroke-width="8" stroke-linecap="round" stroke-dasharray="{length * share:.2f} 400" transform="rotate(-90 50 50)"/>' if share > 0.002 else ""
            svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{n}" height="{n}" viewBox="0 0 100 100"><defs><linearGradient id="run" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{color}"/><stop offset="1" stop-color="{end}"/></linearGradient></defs><circle cx="50" cy="50" r="{r}" fill="none" stroke="{c["text"]}" stroke-opacity=".10" stroke-width="8"/>{arc}</svg>'
            try: loader = GdkPixbuf.PixbufLoader(); loader.write(svg.encode()); loader.close(); picture.set_from_pixbuf(loader.get_pixbuf())
            except GLib.Error: pass                                 # the number alone is enough
        def flow():
            """Moves the arc towards the newest value in small steps."""
            if not picture.get_parent(): return False
            gap = now["to"] - now["at"]
            if abs(gap) < 0.002: now["at"] = now["to"]; now["moving"] = False
            else: now["at"] += gap * 0.22
            draw(now["at"], now["state"]); return now["moving"]
        def show(share, state=""):
            share = min(1, max(0, share)); text.set_text(f"{int(share * 100)} %"); [mark(text, state == x, x) for x in ("done", "failed")]
            if share == now["to"] and state == now["state"]: return
            now.update(to=share, state=state)
            if not now["moving"]: now["moving"] = True; GLib.timeout_add(40, flow)
        text.set_text("0 %"); draw(0, ""); return over, show

    def start_page(self):
        """Same picture as the end of the start animation, while the program gets ready."""
        p = self.frame(dock=False, bar=False); p.set_valign(Gtk.Align.CENTER); p.set_spacing(0); mark(self, True, "boot"); visit = self.visit
        over = Gtk.Overlay(); ring, bar = Gtk.Image(), Gtk.Image(); over.add(ring); logo = self.picture(96); logo.set_halign(Gtk.Align.CENTER); logo.set_valign(Gtk.Align.CENTER); over.add_overlay(logo)
        name = label("OSStudio Revive", "brand", xalign=0.5); name.set_margin_top(self.px(18)); sub = label("Festplatten retten & sichern", "sub", xalign=0.5); sub.set_margin_top(self.px(6))
        line = row(self.px(10)); line.set_halign(Gtk.Align.CENTER); line.set_margin_top(self.px(32)); bar.set_margin_top(self.px(24))
        for i, text in enumerate(("System", "Geräte", "Bereit")):
            if i: dash = Gtk.Box(); dash.set_size_request(self.px(18), self.px(2)); dash.set_valign(Gtk.Align.CENTER); mark(dash, True, "stepdash"); line.pack_start(dash, False, False, 0)
            chip = row(self.px(6)); mark(chip, True, "stepchip"); mark(chip, i < 2, "done"); chip.pack_start(self.icon("object-select" if i < 2 else "media-record", 12), False, False, 0); chip.pack_start(label(text), False, False, 0); line.pack_start(chip, False, False, 0)
        colors = ("#2882ff", "#4aa8ff", "#64d2ff", "#3cabff", "#0a84ff", "#5b72fb", "#8a68f8", "#bf5af2")
        def paint(picture, width, height, box, inside):
            try: loader = GdkPixbuf.PixbufLoader(); loader.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.px(width)}" height="{self.px(height)}" viewBox="{box}">{inside}</svg>'.encode()); loader.close(); picture.set_from_pixbuf(loader.get_pixbuf())
            except GLib.Error: pass
        def turn():
            if visit != self.visit: return False
            t = time.monotonic(); at = t * 220 % 360; length = 2 * 3.14159265 * 82; part = length * 0.04
            arc = "".join(f'<circle cx="95" cy="95" r="82" fill="none" stroke="{c}" stroke-opacity="{min(1, (i + 1) / 4)}" stroke-width="4" stroke-dasharray="{part + 0.6:.2f} 600" transform="rotate({at + i * 14.4:.1f} 95 95)"/>' for i, c in enumerate(colors))
            paint(ring, 190, 190, "0 0 190 190", f'<circle cx="95" cy="95" r="93" fill="#0a84ff" fill-opacity=".14"/><circle cx="95" cy="95" r="82" fill="none" stroke="#fff" stroke-opacity=".07" stroke-width="4"/>{arc}')
            x = (t * 0.8 % 1.4 - 0.2) * 240 - 45
            paint(bar, 240, 4, "0 0 240 4", f'<defs><linearGradient id="g"><stop offset="0" stop-color="#0a84ff" stop-opacity="0"/><stop offset=".4" stop-color="#0a84ff"/><stop offset=".7" stop-color="#64d2ff"/><stop offset="1" stop-color="#0a84ff" stop-opacity="0"/></linearGradient><clipPath id="c"><rect width="240" height="4" rx="2"/></clipPath></defs><g clip-path="url(#c)"><rect width="240" height="4" fill="#98989d" fill-opacity=".2"/><rect x="{x:.1f}" width="90" height="4" fill="url(#g)"/></g>')
            return True
        turn(); GLib.timeout_add(33, turn); self.add_all(over, name, sub, line, bar); self.shown()
    def after_start(self):
        if self.known: self.go("home")
        else: self.assistant(0)
        for r in [r for r in self.kept if r.pop("news", None)]:      # a load test that never ended
            def keep(r=r):
                with self.saving: core.keep_report(r)
            self.work(keep, lambda *_: None); self.message(f"Belastungstest „{r['title']}“", f"{r['machine']}: {r['message']} Der Bericht geht an OS Studio.")
        return False
    def show_link(self, ok, text):
        self.link_state = (ok, text)
        w = self.link
        if not w or not w.get_parent(): return
        w.set_text(text if len(text) < 44 else "Werkstatt-Datenbank"); mark(self.lamp, ok is True, "good"); mark(self.lamp, ok is False, "warning")

    def go(self, section):
        self.section = section
        if section == "home": self.home()
        elif section == "wifi": self.wifi_page()
        elif section == "settings": self.settings_page()
        elif section == "saved": self.saved_page()
        elif self.task and (self.task.kind == section or self.task.active and section != "rescue"): self.show_task()
        elif section == "test": self.test_page()
        elif section == "intake": self.intake_page()
        elif section == "profile": self.profile_page()
        elif section == "stress": self.stress_page()
        elif section == "restore": self.restore_page()
        elif section == "backup": self.backup_page()
        elif section == "password": self.password_page()
        elif section in ("undelete", "clone", "erase", "virus", "windows"): self.tool_page(section)
        elif self.job: self.show_progress()
        elif self.disks: self.show_rescue()
        else: self.find_disks()

    # ---------------------------------------------------------------- overview
    def home(self):
        self.frame(); self.page.set_spacing(self.px(14)); hour = time.localtime().tm_hour; visit = self.visit; job, task = self.job, self.task
        self.add_all(self.header("Guten Morgen" if 5 <= hour < 11 else "Hallo" if 11 <= hour < 18 else "Guten Abend", "Alles auf einen Blick – Rechner, Festplatten, Verbindung und laufende Vorgänge."))
        now = self.running()
        def status(glyph, caption, key):
            """One of the four cards on top. Returns (button, set(title, detail, badge))."""
            box = column(self.px(5)); box.set_valign(Gtk.Align.START); top = row(self.px(9)); badge = label("", "badge"); badge.set_valign(Gtk.Align.CENTER); badge.set_no_show_all(True)
            title, detail = label("…", "h2", wrap=True, chars=20), label("", "dim", wrap=True, chars=24); title.set_margin_top(self.px(4))
            top.pack_start(self.tile(glyph, "accent", 30), False, False, 0); top.pack_start(label(caption, "sub"), False, False, 0); top.pack_end(badge, False, False, 0)
            for w in (top, title, detail): box.pack_start(w, False, False, 0)
            def show(name, text="", state=None):
                title.set_text(name); detail.set_text(text); badge.set_visible(bool(state))
                if state: badge.set_text(state[0]); [mark(badge, x == state[1], x) for x in ("good", "warning", "bad", "unknown")]
            b = self.button("", lambda: self.go(key), "card", box); b.set_size_request(-1, self.px(126)); return b, show
        (one, computer), (two, drives), (three, net), (four, work) = [status(*x) for x in (("profile", "Dieser Rechner", "profile"), ("disk", "Festplatten", "rescue"), ("wifi", "Internet", "wifi"), ("restart", "Vorgang", "rescue" if not task or now is job else task.kind))]
        self.add_all(self.grid([one, two, three, four], 4 if self.columns3 else 2))
        def show_specs():
            facts = {n: v.split(" · ")[0] for n, v in self.facts}; charge = facts.get("Akku", "").replace(" der ursprünglichen Kapazität", "")
            computer(core.machine() or "Unbekannter Rechner", " · ".join(x for x in (facts.get("Prozessor"), facts.get("Arbeitsspeicher")) if x) or "Wird ermittelt …", (f"Akku {charge}", "unknown") if charge[:1].isdigit() else None)
        def show_net(name, seen=True): net(name or "Nicht verbunden", "Berichte gehen an OS Studio" if name else "Netzwerkkabel oder WLAN" if seen else "Wird geprüft …", ("Verbunden", "good") if name else ("Aus", "warning") if seen else None)
        show_specs(); drives("Wird gesucht …"); show_net(self.net or "", self.net is not None)
        bar = Gtk.ProgressBar(); bar.set_margin_top(self.px(6)); bar.set_no_show_all(True); four.get_child().pack_start(bar, False, False, 0)
        def show_work():
            if not now: work("Nichts läuft", "Bereit"); return
            on = now.active; share = now.report.get("progress", 0); name = "Rettung" if now is job else now.name
            work(f"{name} · {int(share * 100)} %" if on else name, now.report.get("title", ""), ("Läuft", "good") if on else ("Beendet", "unknown")); mark(four, on, "active"); bar.set_fraction(min(1, max(0, share))); bar.set_visible(on)
        show_work(); self.live = (self.visit, show_work)
        def action(key):
            line = row(self.px(13)); text = column(self.px(2)); text.set_valign(Gtk.Align.CENTER); title, detail = label(APPS[key][0], "h2"), label(APPS[key][2], "dim")
            for w in (title, detail): w.set_ellipsize(Pango.EllipsizeMode.END); text.pack_start(w, False, False, 0)
            line.pack_start(self.tile(key, "red" if key == "erase" else "accent", 38), False, False, 0); line.pack_start(text, True, True, 0); arrow = self.icon("go-next", 13); mark(arrow, True, "chevron"); line.pack_end(arrow, False, False, 0); return self.button("", lambda: self.go(key), "card", line)
        for name, keys in (("Daten", ("rescue", "restore", "backup", "saved", "undelete", "clone", "erase")), ("Rechner", ("intake", "test", "stress", "virus", "windows", "password", "profile", "settings"))):
            title = label(name, "section"); title.set_margin_top(self.px(4)); self.add_all(title, self.grid([action(k) for k in keys], 3 if self.columns3 else 2 if self.wide else 1))
        self.shown()
        def found(result, error):
            if result is not None and not now: self.disks = result; self.keep_choice()
            if visit != self.visit: return
            n = len(self.disks); drives("Keine Festplatte" if not n else "1 Festplatte" if n == 1 else f"{n} Festplatten", " · ".join(d.name for d in self.disks[:3]) or "Bitte anschließen")
            if result is not None: self.work(lambda: core.profile(result, self.health), known)
        def known(facts, error):
            if facts is None: return
            self.facts = facts; self.power = core.charge()
            if visit == self.visit: show_specs()
        def connected(name, _):
            self.show_net(name)
            if visit == self.visit: show_net(name)
        if now: found(None, None)
        else: self.work(core.disks, found)
        self.work(core.online, connected)

    # ---------------------------------------------------------------- earlier rescues on the target drives
    def busy(self): return bool(self.job and self.job.active or self.task and self.task.active) or self.preparing or bool(self.job) and self.ejected == "busy"
    def saved_page(self):
        self.frame(); visit = self.visit; self.app_header("saved", "Gerettete Daten auf den angeschlossenen Zielfestplatten. Was du hier löschst, ist endgültig weg.")
        area = column(self.px(12)); self.add_all(area)
        if self.busy(): area.pack_start(self.note("Solange gerettet oder gesucht wird, kann nichts gelöscht werden. Bitte gleich noch einmal öffnen."), False, False, 0); self.shown(); return
        spin = Gtk.Spinner(); spin.set_size_request(self.px(32), self.px(32)); spin.start(); area.pack_start(spin, False, False, 0); self.shown(); self.preparing = True
        def found(items, error):
            self.preparing = False
            if visit != self.visit: return
            for w in area.get_children(): w.destroy()
            if error or not items: area.pack_start(self.note(error) if error else label("Keine früheren Rettungen gefunden. Bitte die Zielfestplatte anschließen.", "sub", wrap=True), False, False, 0)
            for x in items or []:
                state = {"done": ("Fertig", "good"), "paused": ("Angehalten", "warning"), "running": ("Unterbrochen", "warning")}.get(x["state"], ("Fehlgeschlagen", "bad")); t = time.localtime(x["started"])
                def back(x=x): self.choice["restore"] = {"wish": x["key"]}; self.go("restore")
                end = row(self.px(12)); badge = label(state[0], "badge", state[1]); badge.set_valign(Gtk.Align.CENTER); end.pack_start(badge, False, False, 0); end.pack_start(self.button("Zurückspielen …", back), False, False, 0); end.pack_start(self.button("Löschen …", lambda x=x: self.delete_saved([x])), False, False, 0)
                area.pack_start(self.card(self.titled("drive-harddisk", "accent", x["title"] or x["disk"], f"{x['disk']} · {core.size(x['bytes'])} · {t.tm_mday}. {MONTHS[t.tm_mon - 1]} {t.tm_year} · auf „{x['target']}“", end, chars=80)), False, False, 0)
            if items and len(items) > 1: self.foot.pack_end(self.button(f"Alle {len(items)} löschen …", lambda: self.delete_saved(items)), False, False, 0); self.foot.show_all()
            area.show_all()
        self.work(lambda: core.earlier(core.disks()), found)
    def delete_saved(self, items):
        if self.busy(): return
        what = f"„{items[0]['title'] or items[0]['disk']}“" if len(items) == 1 else f"{len(items)} Rettungen"
        if not self.dialog(f"{what} endgültig löschen?", f"{core.size(sum(x['bytes'] for x in items))} gerettete Daten werden gelöscht. Das lässt sich nicht rückgängig machen.", [("Abbrechen", False, "plain"), ("Löschen", True, "stop")], "user-trash", "red"): return
        self.waiting("Wird gelöscht …", dock=False)
        def done(_, error):
            self.go("saved")
            if error: self.message("Nicht alles gelöscht", error)
        names = {x["target"] for x in items}
        self.erase({n: [x["key"] for x in items if x["target"] == n] for n in names}, done)
    def erase(self, wanted, done):
        """`wanted`: {drive name: keys}. The reports in OS Studio then say that the data is gone."""
        self.preparing = True
        def go():
            gone = set(); here = core.disks()
            try:
                for name, keys in wanted.items(): gone |= core.delete_earlier(here, name, keys)
            finally:
                for key in gone:
                    if self.reporter: self.reporter.erased(key)
            return gone
        def ready(gone, error): self.preparing = False; done(gone, error)
        self.work(go, ready)

    # ---------------------------------------------------------------- setup assistant
    STEPS = ("Bildschirm", "Tastatur", "Internet", "Fertig")
    def assistant(self, at):
        self.section = "assistant"; self.at = at; self.sheet(at); self.steps_seen = max(self.steps_seen, at)
        if at == 0:
            self.stage_title("video-display", "accent", "Willkommen bei OSStudio Revive", "Kurz einrichten, dann kann es losgehen. Ist das Bild so gut lesbar?")
            if self.screens: self.part("Auflösung", self.resolutions())
            self.part("Größe von Schrift und Knöpfen", self.size_chips()); self.part("Aussehen", self.theme_cards())
        elif at == 1:
            self.stage_title("input-keyboard", "accent", "Welche Tastatur ist angeschlossen?", "Damit Auftragsnummern und WLAN-Passwörter richtig ankommen.")
            cards = self.keyboards(2); self.part("Tastatur", cards); self.part("Ausprobieren", self.test_field)
        elif at == 2:
            self.stage_title("network-wireless", "accent", "Mit dem Internet verbinden", "Dann erscheint jede Rettung automatisch in OS Studio. Ohne Internet geht es auch, sie wird später übertragen."); self.wifi_cards()
        else:
            self.stage_title("object-select", "accent", "Alles bereit", "Diese Einstellungen kannst du jederzeit unten im Dock unter „Einstellungen“ ändern.")
            mode = self.screens[0]["current"] if self.screens else None; kb = core.KEYBOARDS[self.settings["keyboard"]]; net = label("Wird geprüft …", "dim", wrap=True, chars=26); cards = []
            for icon, color, name, text in (("video-display", "accent", "Bildschirm", f"{mode[0]} × {mode[1]}" if mode else "Automatisch"), ("input-keyboard", "accent", "Tastatur", f"{kb[2]} · {kb[3]}"),
                                            ("network-wireless", "teal", "Internet", net), ("network-server", "accent", "Werkstatt-Datenbank", self.link_state[1])):
                cards.append(self.card(self.titled(icon, color, name, text, size=44, chars=24)))
            visit = self.visit; self.work(core.online, lambda name, _: visit == self.visit and net.set_text(name or "Nicht verbunden"))
            self.add_all(self.grid(cards, 2 if self.wide else 1)); self.part("So geht es weiter", self.card(self.titled("drive-harddisk", "accent", "1. Kaputte Festplatte anschließen", "Von ihr wird nur gelesen."), self.titled("drive-harddisk-usb", "accent", "2. Leere Festplatte im Format ExFAT anschließen", "Darauf landen die geretteten Daten."), self.titled("media-playback-start", "green", "3. „Festplatte retten“ öffnen und starten", "Alles Weitere läuft von selbst."), spacing=14))
        if at: self.foot.pack_start(self.button("Zurück", lambda: self.assistant(at - 1)), False, False, 0)
        last = at == len(self.STEPS) - 1
        go = self.button("Los geht’s" if last else "Weiter", self.finish_setup if last else lambda: self.assistant(at + 1), "go"); self.foot.pack_end(go, False, False, 0)
        if at == 0: self.foot.pack_end(self.button("Einrichtung überspringen", self.finish_setup), False, False, 0)
        self.shown(); go.grab_focus()
        if at == 1: self.test_field.grab_focus()
    def finish_setup(self):
        if self.screens and self.screens[0]["current"]: self.settings["screens"][self.key()] = list(self.screens[0]["current"])
        self.store(); self.go("home")
    def key(self): return core.screen_key(self.screens[0]["name"] if self.screens else "")
    def store(self):
        copy = dict(self.settings, screens=dict(self.settings["screens"]))
        def save():
            with self.saving: core.save_settings(HERE, copy)
        self.work(save, lambda *_: None)
    def restore_screen(self):
        want = self.settings["screens"].get(self.key())
        if self.screens and want and tuple(want) != self.screens[0]["current"] and tuple(want) in self.screens[0]["modes"]:
            try: core.set_mode(self.screens[0]["name"], want); self.screens = core.screens()
            except RuntimeError: pass

    def again(self):
        """Redraws the page the user is on, after the look changed."""
        if self.section == "assistant": self.assistant(self.at)
        else: self.go(self.section)
    def grid(self, buttons, columns):
        g = Gtk.Grid(); g.set_row_spacing(self.px(14)); g.set_column_spacing(self.px(14)); g.set_column_homogeneous(True)
        for i, b in enumerate(buttons): b.set_hexpand(True); g.attach(b, i % columns, i // columns, 1, 1)
        return g
    def chips(self, options, current, action):
        line = Gtk.FlowBox(); line.set_selection_mode(Gtk.SelectionMode.NONE); line.set_max_children_per_line(8); line.set_column_spacing(self.px(6)); line.set_row_spacing(self.px(6)); line.set_homogeneous(False)
        for value, name in options: b = self.button(name, lambda v=value: action(v), "chip"); mark(b, value == current); line.add(b)
        for c in line.get_children(): c.set_can_focus(False)
        return line
    def resolutions(self):
        screen = self.screens[0]; cards = []
        for m in core.useful_modes(screen):
            on = m == screen["current"]; line = row(self.px(10)); line.pack_start(self.screen_drawing(m, on), False, False, 0); text = column(self.px(2)); text.set_valign(Gtk.Align.CENTER); text.pack_start(label(f"{m[0]} × {m[1]}", "name"), False, False, 0)
            text.pack_start(label("Empfohlen" if m == screen["best"] else core.aspect(m), "dim"), False, False, 0); line.pack_start(text, False, False, 0)
            b = self.button("", lambda m=m: self.pick_mode_of_screen(m), "item", line); mark(b, on); cards.append(b)
        return self.grid(cards, 3 if self.wide else 2)
    def size_chips(self): return self.chips(core.SIZES, min((s for s, _ in core.SIZES), key=lambda s: abs(s - self.zoom)), self.pick_size)
    def theme_cards(self):
        line = row(self.px(14))
        for value, name in (("dark", "Dunkel"), ("light", "Hell")):
            box = column(self.px(8)); box.pack_start(self.theme_drawing(value), False, False, 0); box.pack_start(label(name, "name", xalign=0.5), False, False, 0)
            b = self.button("", lambda v=value: self.pick_theme(v), "item", box); mark(b, value == self.settings["theme"]); line.pack_start(b, False, False, 0)
        return line
    def display_cards(self, both=False):
        first = [self.card(self.titled("video-display", "accent", "Auflösung", "Du wirst danach gefragt, ob das Bild passt. Sonst wird sie zurückgestellt."), self.resolutions())] if self.screens else []
        size = self.card(self.titled("preferences-desktop-font", "accent", "Größe von Schrift und Knöpfen"), self.size_chips()); look = self.card(self.titled("display-brightness", "accent", "Aussehen"), self.theme_cards())
        if both and self.columns3: right = column(self.px(14)); right.pack_start(size, False, False, 0); right.pack_start(look, True, True, 0); self.add_all(self.grid(first + [right], 2))
        else: self.add_all(*first, size, look)
    def pick_size(self, size): self.settings["size"] = size; self.apply_look(); self.changed_look()
    def pick_theme(self, theme): self.settings["theme"] = theme; self.apply_look(); self.changed_look()
    def changed_look(self):
        self.again()
        if self.section == "settings": self.store()
    def pick_mode_of_screen(self, mode):
        screen = self.screens[0]; old = screen["current"]
        if mode == old: return
        def switch(m, then):
            def done(_, error):
                self.screens = core.screens() or self.screens; self.apply_look()
                GLib.timeout_add(900, lambda: (self.again(), GLib.timeout_add(350, lambda: (then(error), False)[1]), False)[2])       # the window has its new size by then, and the page is drawn before a dialog darkens it
            # A narrow page first: a window never gets smaller than what it shows.
            self.waiting("Auflösung wird geändert …", dock=False); self.page.set_size_request(-1, -1); self.foot.set_size_request(-1, -1)
            GLib.timeout_add(250, lambda: (self.work(lambda: core.set_mode(screen["name"], m), done), False)[1])
        def check(error):
            if error: self.message("Auflösung nicht möglich", error); return
            if self.dialog("Ist das Bild so in Ordnung?", "Sonst wird in %s Sekunden die alte Auflösung wiederhergestellt.", [("Zurückstellen", False, "plain"), ("Behalten", True, "go")], "video-display", "accent", 15):
                self.settings["screens"][self.key()] = list(mode)
                if self.section == "settings": self.store()
            elif old: switch(old, lambda *_: None)
        switch(mode, check)
    def keyboards(self, columns):
        """Layouts as key caps; also makes the field for trying them."""
        def pick(i):
            self.settings["keyboard"] = i; core.set_keyboard(i)
            for n, b in enumerate(cards): mark(b, n == i)
            self.test_field.grab_focus()
            if self.section == "settings": self.store()
        cards = []
        for i, (layout, _, name, detail) in enumerate(core.KEYBOARDS):
            line = row(self.px(12)); key = Gtk.Box(); mark(key, True, "key"); key.set_size_request(self.px(38), self.px(34)); key.set_valign(Gtk.Align.CENTER); key.pack_start(label(layout[:2].upper(), xalign=0.5), True, True, 0); line.pack_start(key, False, False, 0)
            text = column(self.px(2)); text.pack_start(label(name, "name"), False, False, 0); text.pack_start(label(detail, "dim"), False, False, 0); line.pack_start(text, False, False, 0)
            b = self.button("", lambda i=i: pick(i), "item", line); mark(b, i == self.settings["keyboard"]); cards.append(b)
        self.test_field = Gtk.Entry(); self.test_field.set_placeholder_text("Hier ausprobieren: z y ä ö ü ß @")
        return self.grid(cards, columns)
    def keyboard_cards(self):
        cards = self.keyboards(4 if self.wide else 2); self.add_all(self.card(self.titled("input-keyboard", "accent", "Tastatur"), cards, self.test_field))
    def settings_page(self):
        self.frame(); self.app_header("settings", "Werden auf dem Stick gespeichert. Die Auflösung merkt er sich für jedes Computermodell."); self.display_cards(both=True); self.keyboard_cards()
        self.add_all(self.card(self.titled("preferences-system", "accent", "Einrichtung", "Alle Schritte noch einmal durchgehen.", self.button("Einrichtung starten", lambda: self.assistant(0)))))
        self.add_all(self.software_card()); self.shown()
    def software_card(self):
        box = column(self.px(10)); box.pack_start(self.titled("system-software-update", "accent", "Software", f"OSStudio Revive {core.VERSION}", chars=60), False, False, 0)
        if self.reporter and not self.remote:
            status = label("", "dim", wrap=True, chars=60); btn = self.button("Nach Updates suchen", None, icon="view-refresh")
            btn.connect("clicked", lambda *_: self.check_update(status, btn)); box.pack_start(btn, False, False, 0); box.pack_start(status, False, False, 0)
        else: box.pack_start(label("Updates kommen über die Werkstatt-Datenbank, sobald der Rechner im Internet ist. Ohne Verbindung einen neuen Stick mit „USB erstellen“ aufspielen.", "dim", wrap=True, chars=60), False, False, 0)
        return self.card(box)
    def check_update(self, status, btn):
        if not self.reporter or self.busy(): return
        btn.set_sensitive(False); status.set_text("Es wird nach Updates gesucht …")
        def look():
            if not self.reporter.token: self.reporter.login()
            return core.program_update(self.reporter.call)
        def done(record, error):
            btn.set_sensitive(True)
            if error: status.set_text("Keine Verbindung zum Server. Bitte das Internet prüfen.")
            elif record: status.set_text(""); self.offer_update(record)
            else: status.set_text(f"OSStudio Revive {core.VERSION} ist aktuell.")
        self.work(look, done)
    def offer_update(self, record):
        if getattr(self, "updating", False) or self.busy(): return
        version = record.get("version", ""); notes = (record.get("notes") or "").strip()
        if not self.dialog(f"Neue Version {version} verfügbar", (notes + "\n\n" if notes else "") + "Jetzt herunterladen und installieren? Danach einmal neu starten, dann ist sie aktiv.", [("Später", False, "plain"), ("Aktualisieren", True, "go")], "system-software-update", "accent"): return
        self.updating = True; self.waiting(f"Version {version} wird installiert …", dock=False)
        def go(): return core.apply_program_update(record)
        def done(new, error):
            self.updating = False
            if error: self.go("settings"); self.message("Update nicht möglich", error); return
            if self.dialog("Update installiert", f"Version {new} ist installiert. Beim nächsten Start ist sie aktiv. Jetzt neu starten?", [("Später", False, "plain"), ("Neu starten", True, "go")], "system-software-update", "accent", power=True): self.end(True)
            else: self.go("settings")
        self.work(go, done)

    # ---------------------------------------------------------------- internet
    def wifi_page(self):
        self.frame(); self.app_header("wifi", "Damit Rettungen und Berichte automatisch in OS Studio erscheinen."); self.wifi_cards(); self.shown()
    def wifi_cards(self):
        visit = self.visit; state = self.titled("network-server", "accent", "Verbindung wird geprüft …"); status = self.card(state); area = column(self.px(10)); self.add_all(status, area)
        area.pack_start(self.titled("network-wireless", "accent", "WLAN wird gesucht …"), False, False, 0)
        def checked(name, _):
            if visit != self.visit: return
            if self.section == "wifi": self.show_net(name)
            state.destroy(); status.pack_start(self.titled("network-wired" if name == "Netzwerkkabel" else "network-wireless", "green" if name else "orange", f"Verbunden über {name}" if name else "Nicht verbunden",
                                                           "Hier ist nichts weiter zu tun." if name else "Netzwerkkabel einstecken, ein iPhone per USB anschließen oder unten ein WLAN auswählen.", chars=100), False, False, 0); status.show_all()
        def refill():
            for w in area.get_children(): w.destroy()
        def found(nets, error):
            if visit != self.visit: return
            refill()
            if not nets: area.pack_start(self.card(self.titled("network-wireless-offline", "orange", "Kein WLAN gefunden", "Manche Rechner brauchen dafür Treiber, die nicht auf dem Stick sind. Ein Netzwerkkabel oder ein iPhone per USB geht immer.", chars=100)), False, False, 0)
            else:
                box = self.card(self.titled("network-wireless", "accent", "WLAN auswählen"))
                for name, strength, locked in nets[:12]:
                    line = row(self.px(10)); line.pack_start(self.icon("network-wireless-signal-" + ("excellent" if strength > 75 else "good" if strength > 50 else "ok" if strength > 25 else "weak")), False, False, 0)
                    line.pack_start(label(name), False, False, 0)
                    if locked: line.pack_end(self.icon("network-wireless-encrypted", 14), False, False, 0)
                    box.pack_start(self.button("", lambda n=name, l=locked: self.wifi_login(n, l), "item", line), False, False, 0)
                area.pack_start(box, False, False, 0)
            area.pack_start(self.button("Neu suchen", self.again, icon="view-refresh"), False, False, 0); area.get_children()[-1].set_halign(Gtk.Align.START); area.show_all()
        self.work(core.online, checked); self.work(core.wifi_networks, found)
    def secret_dialog(self, title, icon, text, hint, yes, busy, action, needed=True):
        """Asks for a password and stays open until action(secret, done) worked. Returns True then."""
        d, box = self.pane(title); info = label(text, "sub", wrap=True); info.set_max_width_chars(40)
        password = Gtk.Entry(); password.set_visibility(False); password.set_placeholder_text(hint); password.set_width_chars(34)
        eye = Gtk.CheckButton(label="Passwort anzeigen"); eye.connect("toggled", lambda c: password.set_visibility(c.get_active())); state = {"open": True}
        def send():
            secret = password.get_text() if needed else ""
            if needed and not secret: return
            go.set_sensitive(False); info.set_text(busy)
            def done(_, error):
                if not state["open"]: return
                if error: go.set_sensitive(True); info.set_text(error)
                else: d.response(1)
            action(secret, done)
        go = self.button(yes, send, "go"); foot = row(self.px(10)); foot.set_halign(Gtk.Align.END); foot.pack_start(self.button("Abbrechen", lambda: d.response(0)), False, False, 0); foot.pack_start(go, False, False, 0)
        password.connect("activate", lambda *_: go.get_sensitive() and send())
        for w in (self.titled(icon, "accent", label(title, "h2"), info, size=46),) + ((password, eye) if needed else ()) + (foot,): box.pack_start(w, False, False, 0)
        d.show_all(); (password if needed else go).grab_focus(); self.asking = True; self.asked = d; ok = d.run() == 1; state["open"] = False; self.asking = False; self.asked = None; d.destroy(); return ok
    def wifi_login(self, name, locked):
        if self.remote: return
        def connect(secret, done): self.work(lambda: core.wifi_connect(name, secret), lambda r, e: (not e and self.reporter and self.reporter.wake.set(), done(r, e)))
        ok = self.secret_dialog(name, "network-wireless", "Passwort eingeben" if locked else "Offenes WLAN ohne Passwort", "WLAN-Passwort", "Verbinden", "Wird verbunden …", connect, locked)
        if ok and self.section in ("wifi", "assistant"): self.again()

    # ---------------------------------------------------------------- rescue: three columns side by side, like “USB erstellen”
    def find_disks(self):
        self.section = "rescue"; self.waiting("Festplatten werden gesucht …"); visit = self.visit
        def done(disks, error):
            if disks is not None: self.disks = disks; self.keep_choice()
            if visit == self.visit: self.show_rescue(error)
        self.work(core.disks, done)
    def keep_choice(self):
        """After a new search: the same disk stays selected if it is still connected."""
        same = [d for d in self.disks if self.source and d.path == self.source.path and d.serial == self.source.serial]; self.source = same[0] if same else None
        if not self.source: self.target = None
        self.health = {p: h for p, h in self.health.items() if p in [d.path for d in self.disks]}
    def step_card(self, number, title, active, done=False, end=None):
        """`active`: this is what to do next, `done`: a green tick instead of the number."""
        box = column(self.px(11)); mark(box, True, "card"); mark(box, active, "active"); top = row(self.px(8)); pill = label(f"{number} · {title}" if number else title, "pill"); mark(pill, active, "active"); mark(pill, done and not active, "done"); pill.set_valign(Gtk.Align.CENTER); top.pack_start(pill, False, False, 0)
        if end: top.pack_end(end, False, False, 0)
        top.set_size_request(-1, self.px(34)); box.pack_start(top, False, False, 0); return box
    def hero(self, box, kind, glyph):
        """The coloured field on top of a step, as on “USB erstellen”. Left out when the space is needed for the disks."""
        if len(self.disks) > 2 or self.room_size()[1] / self.zoom < 780: return
        area = Gtk.Box(); area.set_size_request(-1, self.px(88)); mark(area, True, kind); area.pack_start(self.glyph(glyph, 44, self.ink("text" if kind == "hero1" else "accent")), True, True, 0); box.pack_start(area, False, False, 0)
    def item(self, title, detail, action, on, badge=None, extra=None, icon=None):
        """One choice out of several, with a tick on the right."""
        text = column(self.px(3)); top = row(self.px(8)); name = label(title, "name", wrap=True, chars=20); top.pack_start(name, True, True, 0); text.set_valign(Gtk.Align.CENTER)
        if badge: badge.set_valign(Gtk.Align.START); top.pack_end(badge, False, False, 0)
        text.pack_start(top, False, False, 0); text.pack_start(label(detail, "dim", wrap=True, chars=26), False, False, 0)
        if extra: text.pack_start(extra, False, False, 0)
        line = row(self.px(12))
        if icon: line.pack_start(self.tile(icon, "accent", 36), False, False, 0)
        line.pack_start(text, True, True, 0); on and line.pack_end(self.tick(), False, False, 0); b = self.button("", action, "item", line); mark(b, on); return b
    def tick(self): w = self.icon("object-select", 15); mark(w, True, "ticked"); w.set_valign(Gtk.Align.CENTER); return w
    def switch(self, text, on, action):
        """A line with a switch; `action(on)` is called after every change."""
        c = COLORS[self.settings["theme"]]; state = [on]; line = row(self.px(10)); line.pack_start(label(text, wrap=True, chars=30), True, True, 0); place = Gtk.Box(); place.set_valign(Gtk.Align.CENTER); line.pack_end(place, False, False, 0)
        def show():
            [w.destroy() for w in place.get_children()]
            place.pack_start(self.drawing(38, 22, f'<rect width="38" height="22" rx="11" fill="{c["accent"] if state[0] else c["dim"]}" fill-opacity="{1 if state[0] else .38}"/><circle cx="{27 if state[0] else 11}" cy="11.6" r="9" fill="#000" fill-opacity=".18"/><circle cx="{27 if state[0] else 11}" cy="11" r="9" fill="#fff"/>'), False, False, 0); place.show_all()
        def turn(): state[0] = not state[0]; show(); action(state[0])
        show(); return self.button("", turn, "option", line)
    def empty(self, box, glyph, text):
        """Fills a card that has nothing to choose yet."""
        room = column(self.px(14)); room.set_valign(Gtk.Align.CENTER); circle = self.tile(glyph, "accent", 72); circle.set_halign(Gtk.Align.CENTER)
        words = label(text, "sub", wrap=True, xalign=0.5, chars=28); room.pack_start(circle, False, False, 0); room.pack_start(words, False, False, 0); box.pack_start(room, True, True, self.px(10))
    def launch(self, box, begin, button, text):
        """Name, start button and explanation, always at the lower edge of the card."""
        low = column(self.px(12)); self.title_field(low, begin); low.pack_start(button, False, False, 0); low.pack_start(label(text, "dim", wrap=True, chars=30), False, False, 0); box.pack_end(low, False, False, 0)
    def summary(self, box, *lines):
        """What is going to happen, before the start button is pressed."""
        area = column(0); box.pack_start(area, False, False, 0)
        for name, value in lines: area.pack_start(self.fact_line(name, value, 84), False, False, 0)
    def show_rescue(self, error=None):
        self.section = "rescue"; self.frame(); d = self.source; usable, hints = core.targets(self.disks, d) if d else ([], [])
        net = isinstance(self.target, core.NetworkTarget)
        if not net and self.target not in usable:
            old = [t for t in usable if self.target and t.path == self.target.path]; self.target = old[0] if old else usable[0] if len(usable) == 1 else None
        files = bool(d and d.readable_parts)
        if self.mode != "image" and not files: self.mode = "image"
        self.app_header("rescue", "Festplatte wählen, Ziel wählen, fertig. Geht ein Weg nicht, wird der nächste versucht.")
        if error: self.add_all(self.note(error))
        # 1 – the faulty disk
        again = self.button("", self.find_disks, "icon", self.icon("view-refresh", 16)); again.set_tooltip_text("Neu suchen"); one = self.step_card(1, "Festplatte", not d, bool(d), again); self.hero(one, "hero1", "disk"); self.badges = {}
        if not self.disks: self.empty(one, "disk", "Keine Festplatte gefunden. Bitte anschließen und neu suchen. Macs mit Apple-Chip werden nicht unterstützt.")
        for x in self.disks:
            badge = label("Prüfung …", "badge", "unknown"); detail = label("", "dim", wrap=True, chars=30); names = ", ".join(y.label for y in x.parts if y.label and y.label != "EFI")
            facts = " · ".join(y for y in (core.size(x.bytes), "USB" if x.usb else "eingebaut", x.kind and x.kind + "-Festplatte", x.formats, names) if y)
            one.pack_start(self.item(x.name, facts, lambda x=x: self.choose_source(x), x is d, badge, detail, "disk"), False, False, 0); self.badges[x.path] = (badge, detail)
        one.pack_end(label("Von dieser Festplatte wird nur gelesen. Es wird nichts gelöscht oder verändert.", "dim", wrap=True, chars=30), False, False, 0)
        # 2 – target and kind
        two = self.step_card(2, "Ziel", bool(d) and not self.target, bool(self.target)); d and self.hero(two, "hero2", "saved")
        if not d: self.empty(two, "saved", "Wähle zuerst die Festplatte, die gerettet werden soll.")
        if net: two.pack_start(self.item(self.target.name, "Netzlaufwerk (NAS oder Server)", lambda: self.pick_target(self.target), True, icon="wifi"), False, False, 0)
        for t in usable: two.pack_start(self.item(t.label or t.disk.name, f"{t.disk.name} · {core.size(t.bytes)} · {core.WRITABLE[t.fstype]}", lambda t=t: self.pick_target(t), t is self.target, icon="saved"), False, False, 0)
        if d and not usable and not net: two.pack_start(label("Eine Zielfestplatte im Format ExFAT anschließen (größer als die kaputte) und neu suchen – oder unten ein Netzlaufwerk wählen.", "warntext", wrap=True, chars=30), False, False, 0)
        for h in hints: two.pack_start(label(h, "dim", wrap=True, chars=30), False, False, 0)
        if d and not self.remote: two.pack_start(self.button("Netzlaufwerk (NAS oder Server) …", self.network_dialog, icon="network-server"), False, False, 0)
        if d:
            two.pack_start(label("Was soll gerettet werden?", "name"), False, False, 0)
            for mode, name, text in (("image", "Ganze Festplatte", "Empfohlen, auch bei Defekten. Das Abbild öffnest du am Mac."), ("files", "Nur Dateien", "Schneller, für lesbare Festplatten. Klappt es nicht, folgt die ganze Festplatte." if files else "Hier nicht möglich (verschlüsselt oder beschädigt)."),
                                     ("pick", "Nur bestimmte Ordner", self.pick_text() or "Zum Beispiel nur Bilder und Dokumente. Schont die Festplatte.")):
                if mode == "pick" and not files: continue
                b = self.item(name, text, lambda m=mode: self.pick_mode(m), self.mode == mode); b.set_sensitive(mode == "image" or files); two.pack_start(b, False, False, 0)
            self.unlock_row = column(self.px(8)); two.pack_start(self.unlock_row, False, False, 0)
        # 3 – name and start
        ready = bool(d and self.target and (self.mode != "pick" or self.pick)); three = self.step_card(3, "Retten", ready); self.summary(three, ("Von", d.name if d else ""), ("Nach", self.tname(self.target) if self.target else ""), ("Umfang", {"image": "Ganze Festplatte", "files": "Nur Dateien", "pick": "Bestimmte Ordner"}[self.mode]))
        if net and self.mode == "image": three.pack_start(label("Übers Netzwerk ist „Nur Dateien“ meist besser – ein ganzes Abbild braucht dort sehr viel Platz und Zeit.", "dim", wrap=True, chars=40), False, False, 0)
        self.go_button = self.button("Rettung starten", self.start, "go", icon="media-playback-start"); self.go_button.set_sensitive(ready)
        self.launch(three, lambda: self.go_button.get_sensitive() and self.start(), self.go_button, "Unter diesem Namen findest du die Rettung in OS Studio. Du kannst jederzeit anhalten und später weitermachen.")
        self.fill([one, two, three])
        hint = self.icon("dialog-information", 16); box = row(self.px(12)); mark(box, True, "card"); box.pack_start(hint, False, False, 0)
        after = "Danach: Die geretteten Daten liegen im Netzlaufwerk im Ordner „OS-Studio-Rettung“." if net else "Danach: Zielfestplatte an den Mac anschließen und in OS Studio unter Werkstatt → Datenrettung „Daten öffnen“ wählen."
        box.pack_start(label(after, "dim", wrap=True, chars=120), True, True, 0); self.add_all(box)
        self.shown()
        if d: self.show_lock(d)
        if ready: self.entry.grab_focus(); self.entry.set_position(-1)
        self.search += 1; search = self.search
        for x in self.disks:
            if x.path in self.health: self.set_health(x); continue
            def checked(result, error, x=x):
                self.health[x.path] = result or ("unknown", "Zustand nicht lesbar")
                if self.section == "rescue": self.set_health(x)
            self.work(lambda x=x: core.health(x), checked)
    def set_health(self, d):
        badge, detail = self.badges.get(d.path, (None, None))
        if not badge or not badge.get_parent(): return
        level, text = self.health.get(d.path, ("unknown", ""))
        for x in ("good", "warning", "bad", "unknown"): mark(badge, x == level, x)
        badge.set_text({"good": "In Ordnung", "warning": "Auffällig", "bad": "Defekt", "unknown": "Unbekannt"}[level]); detail.set_text(text)
    def choose_source(self, d):
        if self.source is not d: self.pick = None; self.mode = "image" if self.mode == "pick" else self.mode
        self.source = d; self.target = None; self.show_rescue()
    def pick_target(self, t): self.target = t; self.show_rescue()
    def tname(self, t): return t.name if isinstance(t, core.NetworkTarget) else (t.label or t.disk.name)
    def network_dialog(self):
        """Asks for a NAS or server share, mounts it and makes it the rescue target. The password is only used to connect, then dropped."""
        if self.remote: return
        d, box = self.pane("Netzlaufwerk"); fields = {}; kind = ["smb"]
        box.pack_start(self.titled("network-server", "accent", label("Netzlaufwerk (NAS oder Server)", "h2"), label("Die geretteten Daten gehen direkt auf einen Server oder ein NAS im Netzwerk. Es braucht keine Zielfestplatte am Rechner.", "sub", wrap=True, chars=44), size=46), False, False, 0)
        def kinds():
            line = row(self.px(8))
            for k, n in (("smb", "Windows / NAS (SMB)"), ("nfs", "NFS")):
                b = self.button(n, lambda: None, "option"); mark(b, kind[0] == k); b.connect("clicked", lambda _w, k=k, b=b: (kind.__setitem__(0, k), [mark(x, x is b) for x in line.get_children()], user.set_sensitive(k == "smb"), secret.set_sensitive(k == "smb"))); line.pack_start(b, True, True, 0)
            return line
        def field(key, caption, placeholder="", hidden=False):
            box.pack_start(label(caption, "name"), False, False, 0); e = Gtk.Entry(); e.set_width_chars(32)
            if placeholder: e.set_placeholder_text(placeholder)
            if hidden: e.set_visibility(False)
            box.pack_start(e, False, False, 0); fields[key] = e; return e
        box.pack_start(kinds(), False, False, 0)
        field("server", "Adresse", "z. B. 192.168.178.20 oder nas.local")
        field("share", "Freigabe", "z. B. backups")
        field("sub", "Unterordner (freiwillig)", "z. B. Werkstatt")
        user = field("user", "Benutzer", "bei SMB")
        secret = field("secret", "Passwort", hidden=True)
        eye = Gtk.CheckButton(label="Passwort anzeigen"); eye.connect("toggled", lambda c: secret.set_visibility(c.get_active())); box.pack_start(eye, False, False, 0)
        info = label("", "warntext", wrap=True, chars=42); info.set_no_show_all(True); box.pack_start(info, False, False, 0); state = {"open": True}
        def connect():
            t = core.NetworkTarget(kind[0], fields["server"].get_text(), fields["share"].get_text(), fields["sub"].get_text(), user.get_text(), secret.get_text())
            if not t.server or not t.share: info.set_text("Bitte Adresse und Freigabe eingeben."); info.show(); return
            go.set_sensitive(False); info.set_text("Wird verbunden …"); info.show()
            def done(_, error):
                if not state["open"]: return
                if error: go.set_sensitive(True); info.set_text(error)
                else: self.target = t; d.response(1)
            self.work(lambda: (t.mount(), t)[1], done)
        go = self.button("Verbinden", connect, "go"); foot = row(self.px(10)); foot.set_halign(Gtk.Align.END); foot.pack_start(self.button("Abbrechen", lambda: d.response(0)), False, False, 0); foot.pack_start(go, False, False, 0)
        secret.connect("activate", lambda *_: go.get_sensitive() and connect()); box.pack_start(foot, False, False, 0)
        d.show_all(); fields["server"].grab_focus(); self.asking = True; self.asked = d; ok = d.run() == 1; state["open"] = False; self.asking = False; self.asked = None; d.destroy()
        if ok: self.show_rescue()
    def pick_mode(self, mode):
        if mode == "pick": self.folders_page()
        else: self.mode = mode; self.show_rescue()

    # ---------------------------------------------------------------- encrypted disks
    def show_lock(self, d):
        """Offers the password as soon as it is known that the chosen disk has an encrypted area."""
        key, visit, line = (d.path, d.serial), self.visit, self.unlock_row
        def show(names, error=None):
            if names is None: return
            self.crypt[key] = names
            if visit != self.visit or not names: return
            line.pack_start(label(f"Verschlüsselt mit {' und '.join(names)}. Mit dem Passwort des Kunden lassen sich auch die Dateien retten.", "warntext", wrap=True, chars=30), False, False, 0)
            line.pack_start(self.button("Mit Passwort öffnen …", lambda: self.unlock(d), icon="dialog-password"), False, False, 0); line.show_all()
        if key in self.crypt: show(self.crypt[key])
        else: self.work(lambda: core.locked(d), show)
    def unlock(self, d):
        if self.remote: return
        def opening(secret, done): self.work(lambda: self.open_locks(d, secret), done)
        if self.secret_dialog(d.name, "dialog-password", "Passwort oder Wiederherstellungsschlüssel des Kunden. Es wird nicht gespeichert.", "Passwort oder Schlüssel", "Öffnen", "Wird geöffnet, das kann etwas dauern …", opening): self.show_rescue()
    def open_locks(self, d, secret):
        """In the background: opens the disk and looks again, because the opened area has its own file system."""
        core.unlock(d, secret); found = core.disks(); self.disks = self.seen = found; new = next((x for x in found if x.path == d.path and x.serial == d.serial), None)
        if not new: raise RuntimeError("Die Festplatte ist nicht mehr angeschlossen.")
        self.crypt[(d.path, d.serial)] = core.locked(new)
        if self.source and self.source.path == d.path: self.source = new
        return new

    # ---------------------------------------------------------------- only some folders
    def pick_text(self):
        if not self.pick: return ""
        names = [n for k, n, _ in core.GROUPS if k in self.pick["groups"]] + [p.rsplit("/", 1)[-1] or "Alles" for _, p in self.pick["paths"]]
        return "Ausgewählt: " + ", ".join(names[:6]) + (f" und {len(names) - 6} weitere" if len(names) > 6 else "")
    def folders_page(self):
        d = self.source; self.section = "rescue"; self.close_folders(); self.waiting("Ordner werden gelesen …", dock=False); visit = self.visit; self.preparing = True
        def read(): f = core.Folders(d); return f, f.groups()
        def done(found, error):
            self.preparing = False
            if visit != self.visit or self.source is not d or error or not found[0].places:
                if found: self.work(found[0].close, lambda *_: None)
                if visit == self.visit: self.show_rescue(error or "Die Ordner dieser Festplatte sind nicht lesbar. Bitte „Ganze Festplatte“ wählen.")
                return
            self.folders, self.groups_found = found; self.listing = None; old = self.pick or {"groups": [], "paths": []}; self.draft = {"groups": [g for g in old["groups"] if g in self.groups_found], "paths": list(old["paths"])}
            places = list(self.folders.places); self.at_folder = (places[0], "") if len(places) == 1 else None; self.draw_folders()
        self.work(read, done)
    def close_folders(self):
        f, self.folders = self.folders, None
        if f: f.close()
    def draw_folders(self):
        self.frame(dock=False); visit = self.visit; draft = self.draft; self.add_all(self.header("Welche Ordner sollen gerettet werden?", "Oben die üblichen Ordner aller Benutzer, unten jeder andere."))
        def toggle(kind, value):
            (draft[kind].remove if value in draft[kind] else draft[kind].append)(value); bar = self.scroll.get_vadjustment(); height = bar.get_value(); self.draw_folders(); now = self.visit
            GLib.timeout_add(60, lambda: (now == self.visit and self.scroll.get_vadjustment().set_value(height), False)[1])      # the list stays where it was
        icons = dict(desktop="user-desktop", documents="folder-documents", pictures="folder-pictures", movies="folder-videos", music="folder-music", downloads="folder-download", mail="mail-unread")
        tiles = [self.item(("✓  " if k in draft["groups"] else "") + n, "1 Ordner" if self.groups_found[k] == 1 else f"{self.groups_found[k]} Ordner", lambda k=k: toggle("groups", k), k in draft["groups"], self.icon(icons[k], 20)) for k, n, _ in core.GROUPS if k in self.groups_found]
        if tiles: self.add_all(label("Übliche Ordner", "h2"), self.grid(tiles, 4 if self.columns3 else 2))
        box = column(self.px(8)); at = self.at_folder; places = self.folders.places; line = row(self.px(8))
        if at:
            def up(): self.at_folder = (at[0], at[1].rpartition("/")[0]) if at[1] else None if len(places) > 1 else at; self.draw_folders()
            back = self.button("Zurück", up, icon="go-previous"); back.set_sensitive(bool(at[1]) or len(places) > 1); line.pack_start(back, False, False, 0)
        line.pack_start(label(" › ".join([places[at[0]][0]] + [x for x in at[1].split("/") if x]) if at else "Alle Bereiche der Festplatte", "name", wrap=True, chars=70), False, False, 0)
        self.add_all(label("Andere Ordner", "h2"), line, box)
        def fill(names, error):
            if visit != self.visit: return
            if not names: box.pack_start(label("Keine weiteren Ordner hier.", "dim"), False, False, 0)
            for volume, path, name in names or []:
                on = [volume, path] in draft["paths"]; above = any(v == volume and (path.startswith(p + "/") or not p) and p != path for v, p in draft["paths"]); entry = row(self.px(8))
                b = self.item(("✓  " if on or above else "") + name, "Im gewählten Ordner enthalten" if above else "Ausgewählt" if on else "Zum Auswählen anklicken", lambda v=volume, p=path: toggle("paths", [v, p]), on or above, self.icon("folder", 18)); b.set_sensitive(not above)
                entry.pack_start(b, True, True, 0); entry.pack_start(self.button("Öffnen", lambda v=volume, p=path: self.enter_folder(v, p)), False, False, 0); box.pack_start(entry, False, False, 0)
            box.show_all()
        def read():
            self.listing = (at, [(at[0], f"{at[1]}/{n}".strip("/"), n) for n in self.folders.names(*at)] if at else [(v, "", n) for v, (n, _) in places.items()]); return self.listing[1]
        count = len(draft["groups"]) + len(draft["paths"])
        def leave(keep):
            if keep: self.pick = draft; self.mode = "pick"
            elif not self.pick and self.mode == "pick": self.mode = "image"
            self.work(self.close_folders, lambda *_: self.show_rescue())
        self.foot.pack_start(self.button("Abbrechen", lambda: leave(False)), False, False, 0); go = self.button("Auswahl übernehmen", lambda: leave(True), "go"); go.set_sensitive(count > 0); self.foot.pack_end(go, False, False, 0)
        self.shown()
        if self.listing and self.listing[0] == at: fill(self.listing[1], None)
        else: self.work(read, fill)
    def enter_folder(self, volume, path): self.at_folder = (volume, path); self.draw_folders()

    def start(self):
        title = self.title_text = self.entry.get_text().strip()
        if self.busy(): self.message("Es läuft noch etwas anderes", "Bitte warten, bis der laufende Vorgang fertig ist."); return
        if not title: self.message("Auftragsnummer fehlt", "Bitte eine Auftragsnummer oder einen Namen eingeben, damit du die Rettung in OS Studio wiederfindest."); self.entry.grab_focus(); return
        def failed(text): self.show_rescue(); self.message("Zielfestplatte nicht nutzbar", text)
        def again(percent): return self.dialog("Angefangene Rettung gefunden", f"Auf der Zielfestplatte liegt eine angefangene Rettung dieser Festplatte ({percent} %). Dort weitermachen?", [("Neu beginnen", False, "plain"), ("Weitermachen", True, "go")], "media-playback-start", "accent")
        self.begin(self.source, self.target, "files" if self.mode == "pick" else self.mode, title, again, failed, lambda: None, self.pick if self.mode == "pick" else None)
    def begin(self, d, part, mode, title, again, failed, started, pick=None, search=None):
        """Prepares the target disk and starts; the same for orders on this screen and from OS Studio."""
        target = part if isinstance(part, core.NetworkTarget) else core.Target(part); self.preparing = True
        self.waiting("Netzlaufwerk wird vorbereitet …" if isinstance(part, core.NetworkTarget) else "Zielfestplatte wird vorbereitet …", dock=False)          # no way to start a second one meanwhile
        def prepare():
            self.close_folders(); target.mount()
            for _, r in core.saved_reports(target.root):         # reports from a rescue without internet
                if self.reporter and not r.get("synced"): self.reporter.push(r, urgent=True)
            return core.resumable(target.root, d) if mode == "image" else None
        def ready(found, error):
            if error: self.preparing = False; failed(error); return
            resume = found if found and again(int(found[1].get("progress", 0) * 100)) else None
            self.ejected = None; self.job = core.Job(d, target, mode, title, self.changed, self.health.get(d.path, ("unknown", "")), resume, pick, search); self.preparing = False
            self.go("rescue"); self.job.start(); started()
        self.work(prepare, ready)

    # ---------------------------------------------------------------- orders from OS Studio, for computers without a working screen or keyboard
    def watch_disks(self):
        """Keeps the list for OS Studio fresh. Not during a rescue, so nothing disturbs the failing disk."""
        while True:
            if not self.busy():
                try: self.look()
                except (RuntimeError, OSError, ValueError): pass
            time.sleep(10)
    def look(self):
        found = core.disks(); known = {(d.path, d.serial) for d in self.seen}; self.seen = found
        for d in found:
            if (d.path, d.serial) not in known or d.path not in self.health: self.health[d.path] = core.health(d)
            if (d.path, d.serial) not in self.crypt: self.crypt[(d.path, d.serial)] = core.locked(d)
    def order(self, action, data, answer):
        job = self.job; active = bool(job and job.active)
        if action == "start":
            title = str(data.get("title") or "").strip()[:60]; mode = data.get("mode")
            if self.task and self.task.active: return answer(False, f"Auf diesem Rechner läuft gerade: {self.task.name}.")
            if active or self.preparing: return answer(False, "Auf diesem Rechner läuft schon eine Rettung.")
            if job and self.ejected == "busy": return answer(False, "Die Zielfestplatte wird gerade ausgeworfen. Bitte gleich noch einmal versuchen.")
            groups = [k for k, _, _ in core.GROUPS if k in (data.get("groups") or [])]; pick = {"groups": groups, "paths": []} if groups and mode == "files" else None
            if not title or mode not in ("image", "files"): return answer(False, "Bitte eine Auftragsnummer oder einen Namen eingeben.")
            self.preparing = True
            def ready(found, error):
                self.preparing = False
                if error: return answer(False, error)
                d, part = found
                if mode == "files" and not d.readable_parts: return answer(False, "Von dieser Festplatte lassen sich keine einzelnen Dateien lesen. Bitte „Ganze Festplatte“ wählen.")
                self.source, self.target, self.mode, self.title_text, self.pick = d, part, "pick" if pick else mode, title, pick
                def failed(text): self.show_rescue(text); answer(False, text)
                self.begin(d, part, mode, title, lambda percent: data.get("resume", True), failed, lambda: answer(True, "Die Rettung läuft."), pick)
            def find(): self.disks = self.seen = core.disks(); return core.chosen(data, self.seen)
            self.work(find, ready)
        elif action == "unlock":
            if self.busy(): return answer(False, "Auf diesem Rechner läuft gerade eine Rettung.")
            if data.get("problem") or not data.get("secret"): return answer(False, data.get("problem") or "Bitte das Passwort eingeben.")
            self.preparing = True
            def tried(_, error):
                self.preparing = False; answer(not error, error or "Die Festplatte ist geöffnet.")
                if self.section == "rescue" and not self.job: self.show_rescue()
            self.work(lambda: self.open_locks(core.chosen_disk(data, core.disks()), data["secret"]), tried)
        elif action == "delete":
            keys = [k for k in data.get("keys") or [] if isinstance(k, str)][:10]
            if self.busy(): return answer(False, "Auf diesem Rechner läuft gerade eine Rettung. Bitte danach löschen.")
            if not keys: return answer(False, "Es wurde nichts ausgewählt.")
            self.erase({str(data.get("target")): keys}, lambda gone, error: answer(not error, error or " ".join(sorted(gone))))
        elif action == "scan": self.work(self.look, lambda _, error: answer(not error, error or "Festplatten neu gesucht."))
        elif action in ("stop", "skip"):
            if not active: return answer(False, "Es läuft keine Rettung.")
            if action == "stop": job.stop(); answer(True, "Die Rettung wird angehalten.")
            elif job.mode == "image" and job.way: job.skip(); answer(True, "Weiter mit dem nächsten Weg.")
            else: answer(False, "Das geht nur bei „Ganze Festplatte“.")
        elif action in ("restart", "poweroff"): answer(True, "Der Rechner wird neu gestartet." if action == "restart" else "Der Rechner wird ausgeschaltet."); GLib.timeout_add(3000, lambda: (self.end(action == "restart"), False)[1])
        else: answer(False, "Diese Version des Sticks kennt den Befehl nicht. Bitte den Stick neu erstellen.")

    # ---------------------------------------------------------------- screen during remote control
    def remote_control(self, on):
        """A location took over: nothing here reacts any more except restart and power off. Its rescue goes on behind the cover."""
        if on == self.remote or self.section == "off": return
        self.remote = on; self.work(lambda: core.lock_keyboard(on), lambda *_: None); self.room.set_sensitive(not on); self.uncover()
        if on: self.cover()
        if self.asked: self.asked.response(0)                    # an open question counts as cancelled
    def uncover(self):
        if self.lock: self.lock.destroy(); self.lock = None
    def cover(self):
        self.lock = lock = Gtk.Box(); mark(lock, True, "lock"); box = column(self.px(14)); box.set_halign(Gtk.Align.CENTER); box.set_valign(Gtk.Align.CENTER); lock.pack_start(box, True, True, 0)
        logo = self.picture(84); logo.set_halign(Gtk.Align.CENTER); ring, set_ring = self.ring(190); wheel = Gtk.Spinner(); wheel.set_size_request(self.px(44), self.px(44)); wheel.start()
        head = label("Fernwartung gestartet", "h1", xalign=0.5); wait = label("Bitte warten", "h2", xalign=0.5); step = label("", "sub", wrap=True, xalign=0.5, chars=60)
        foot = row(self.px(10)); foot.set_halign(Gtk.Align.CENTER); foot.set_margin_top(self.px(18))
        foot.pack_start(self.button("Neu starten", lambda: self.power_off(restart=True), icon="system-reboot"), False, False, 0); foot.pack_start(self.button("Herunterfahren", self.power_off, icon="system-shutdown"), False, False, 0)
        for w in (logo, head, wait, ring, wheel, step, label("Dieser Rechner wird gerade mit OS Studio gesteuert. Tastatur und Maus sind so lange gesperrt.", "dim", wrap=True, xalign=0.5, chars=60), foot): box.pack_start(w, False, False, 0)
        self.over.add_overlay(lock); lock.show_all()
        def refresh():
            if self.lock is not lock: return False
            job, task = self.job, self.task if self.task and self.task.active else None; active = bool(job and job.active); ring.set_visible(bool(job or task)); wheel.set_visible(not job and not task)
            if task: set_ring(task.report["progress"], ""); wait.set_text(task.name); step.set_text(task.step); return True
            if job:
                r = dict(job.report); set_ring(r.get("progress", 0), "" if active else r["state"]); wait.set_text("Bitte warten" if active else {"done": "Rettung fertig", "paused": "Rettung angehalten"}.get(r["state"], "Rettung nicht abgeschlossen"))
                step.set_text(job.step if active else " ".join(x for x in (r.get("message", ""), {"yes": "Die Zielfestplatte kann jetzt abgezogen werden.", "no": "Die Zielfestplatte erst nach dem Herunterfahren abziehen."}.get(self.ejected, "")) if x))
            else: step.set_text("Zielfestplatte wird vorbereitet …" if self.preparing else "Gleich geht es weiter.")
            return True
        refresh(); GLib.timeout_add(1000, refresh)

    # ---------------------------------------------------------------- 3 – progress
    def show_progress(self):
        r = self.job.report; self.section = "rescue"; self.frame(); self.progress_visit = self.visit; self.ended = False
        self.head = label("Rettung läuft", "h1"); head = column(self.px(6)); head.pack_start(self.head, False, False, 0); head.pack_start(label(f"{r.get('title')} · {self.job.disk.name} → {self.job.target.name}", "sub", wrap=True), False, False, 0)
        ring, self.set_ring = self.ring(230); self.step = label("", "h2", wrap=True, xalign=0.5, chars=40); left = column(self.px(18)); mark(left, True, "card"); mark(left, True, "active"); self.ring_card = left; left.set_valign(Gtk.Align.FILL)
        inner = column(self.px(18)); inner.set_valign(Gtk.Align.CENTER); inner.pack_start(ring, False, False, 0); inner.pack_start(self.step, False, False, 0); left.pack_start(inner, True, True, 0)
        self.way = label("", "pill", "active", xalign=0.5); self.way.set_halign(Gtk.Align.CENTER); inner.pack_start(self.way, False, False, 0); inner.reorder_child(self.way, 0)
        tiles = []; self.values = {}
        for key, icon, color, name in (("saved", "object-select", "green", "Gerettet"), ("bad", "dialog-warning", "orange", "Nicht lesbar"), ("speed", "media-playlist-consecutive", "accent", "Tempo"), ("left", "document-open-recent", "purple", "Restzeit")):
            self.values[key] = label("–", "value"); box = column(self.px(10)); mark(box, True, "card"); top = row(self.px(8)); top.pack_start(self.tile(icon, color, 30), False, False, 0); top.pack_start(label(name, "sub"), False, False, 0); box.pack_start(top, False, False, 0); box.pack_start(self.values[key], False, False, 0)
            box.set_size_request(-1, self.px(100)); tiles.append(box)
        disk = self.job.disk; level = {"good": ("In Ordnung", "good"), "warning": ("Auffällig", "warning"), "bad": ("Defekt", "bad")}.get(r.get("health"), ("Unbekannt", "unknown"))
        right = column(self.px(14)); right.pack_start(self.grid(tiles, 2), False, False, 0)
        right.pack_start(self.card(self.titled("drive-harddisk", "accent", disk.name, core.size(disk.bytes) + (" · " + r["health_detail"] if r.get("health_detail") else ""), label(level[0], "badge", level[1]), chars=30),
                                   self.titled("drive-harddisk-usb", "accent", self.job.target.name, "Ganze Festplatte als Abbild" if self.job.mode == "image" else "Gelöschte Dateien" if self.job.search else "Nur ausgewählte Ordner" if self.job.pick else "Nur Dateien", chars=30), spacing=14), True, True, 0)
        self.add_all(head); self.fill([left, right])
        self.pause = self.button("Anhalten", self.stop, icon="media-playback-pause"); self.foot.pack_start(self.pause, False, False, 0)
        self.other = self.button("Nächsten Weg versuchen", self.skip, icon="media-skip-forward"); self.foot.pack_start(self.other, False, False, 0)
        self.shown(); self.update()
    def changed(self, job):
        if self.reporter: self.reporter.push(job.report, urgent=not job.active)
        GLib.idle_add(self.update)
    def sent(self, report):
        """Remember in the saved report that the database has it."""
        job = self.job
        if report.get("table") == "rescue_checks":
            if self.task and self.task.report["key"] == report["key"] and report["state"] == self.task.report["state"] != "running": self.task.report["synced"] = True
            if report["state"] != "running":
                with self.saving: core.drop_report(report["key"])
            return
        if job and job.report["key"] == report["key"] and not job.active and report["state"] == job.report["state"]:
            job.report["synced"] = True
            if os.path.ismount(job.target.root):
                try: core.write_json(os.path.join(job.folder, core.REPORT), job.report)
                except OSError: pass
    def update(self):
        job = self.job
        if not job: return
        # One snapshot: the job thread may finish while this runs.
        r = dict(job.report); active = r["state"] == "running"; share = r.get("progress", 0)
        if not active and self.ejected is None: self.eject(job)
        self.show_badge()
        if self.section != "rescue" or self.progress_visit != self.visit or self.ended: return
        self.set_ring(share, "" if active else r["state"])
        self.step.set_text(job.step if active else r.get("message", ""))
        self.way.set_text(f"Weg {job.way} von {len(core.WAYS)}" if active and job.mode == "image" and job.way else "Gelöschte Dateien" if job.search else "Festplatte retten"); self.other.set_visible(active and job.mode == "image" and job.way > 1)
        v = self.values; v["saved"].set_text(core.size(r.get("rescued_bytes"))); v["bad"].set_text(core.size(r["bad_bytes"]) if r.get("bad_bytes") else "Nichts")
        moving = active and job.speed > 1; v["speed"].set_text(core.size(job.speed) + "/s" if moving else "–")
        v["left"].set_text(core.duration((job.disk.bytes - r["rescued_bytes"] - r["bad_bytes"]) / job.speed) if moving and job.mode == "image" and share < 0.98 else "–")
        if active: return
        self.ended = True; state = r["state"]
        self.head.set_text({"done": "Fertig", "paused": "Angehalten"}.get(state, "Nicht abgeschlossen"))
        mark(self.ring_card, state != "done", "active"); mark(self.ring_card, state == "done", "finished"); self.pause.destroy(); self.show_ejected()
    def show_ejected(self):
        """Footer after the end: first the target disk is released, then the next one can start."""
        if not self.ended or self.section != "rescue" or self.progress_visit != self.visit: return
        for w in self.foot.get_children(): w.destroy()
        text = {"busy": "Zielfestplatte wird ausgeworfen …", "yes": "Die Zielfestplatte kann jetzt abgezogen werden.", "no": "Zielfestplatte nicht abziehen, sondern zuerst ausschalten."}[self.ejected]
        self.foot.pack_start(label(text, "sub", wrap=True), False, False, 0)
        if self.ejected != "busy": b = self.button("Nächste Festplatte", self.next, "go"); self.foot.pack_end(b, False, False, 0)
        self.foot.show_all()
    def eject(self, job):
        self.ejected = "busy"; self.crypt.clear()               # the rescue closed what a password had opened
        def go():
            for _ in range(20):                                  # let the database confirm first, so the saved report knows it
                if not self.reporter or job.report.get("synced"): break
                time.sleep(0.5)
            return job.target.unmount()
        def done(ok, error):
            if job is self.job: self.ejected = "yes" if ok else "no"; self.show_ejected()
        self.work(go, done)
    def skip(self):
        if self.ask("Diesen Weg überspringen?", "Das Programm macht sofort mit dem nächsten Weg weiter. Was schon gerettet ist, bleibt erhalten.", "Überspringen") and self.job and self.job.active: self.job.skip()
    def stop(self):
        image = self.job.mode == "image"
        if self.ask("Rettung anhalten?" if image else "Kopieren anhalten?", "Du kannst sie später mit derselben Zielfestplatte fortsetzen." if image else "Bereits kopierte Dateien bleiben erhalten.", "Anhalten") and self.job.active:
            if self.pause.get_parent(): self.pause.set_sensitive(False)
            self.job.stop()
    def next(self): self.job = None; self.title_text = ""; self.source = self.target = None; self.mode = "image"; self.pick = None; core.forget(); self.find_disks()

    # ---------------------------------------------------------------- the other tools: choose, confirm, watch, result
    def app_header(self, key, text): self.add_all(self.header(APPS[key][0], text))
    HINTS = {"undelete": "Sucht im freien Speicher nach gelöschten Fotos, Filmen und Dokumenten. Vom Medium wird nur gelesen.", "clone": "Kopiert alles, auch Windows oder macOS. Die neue Festplatte muss mindestens so groß sein wie die alte.",
             "erase": "Überschreibt die ganze Festplatte und prüft danach. Den Nachweis gibt es in OS Studio als PDF.", "virus": "Untersucht die Dateien mit ClamAV. Es wird nichts gelöscht oder verändert.", "windows": "Untersucht zuerst nur. Repariert wird erst, wenn du es bestätigst."}
    def tool_page(self, key, error=None):
        self.section = key; self.frame(); c = self.choice.setdefault(key, {}); here = {(d.path, d.serial, d.bytes): d for d in self.disks}; usable, hints = [], []
        for k in ("disk", "target"):
            if c.get(k) and not isinstance(c[k], core.Part): c[k] = here.get((c[k].path, c[k].serial, c[k].bytes))
        d = c.get("disk"); again = lambda: self.tool_page(key); self.app_header(key, self.HINTS[key])
        if error: self.add_all(self.note(error))
        def choose(**new): c.update(new); again()
        def search():
            self.waiting("Festplatten werden gesucht …"); visit = self.visit
            def done(disks, problem):
                if disks is not None: self.disks = disks; self.keep_choice()
                if visit == self.visit: self.tool_page(key, problem)
            self.work(core.disks, done)
        def disk_item(x, k, why=None):
            detail = " · ".join(y for y in (core.size(x.bytes), "USB" if x.usb else "eingebaut", x.kind and x.kind + "-Festplatte", x.formats, x.serial and "SN " + x.serial) if y)
            b = self.item(x.name, f"{detail}\n{why}" if why else detail, lambda: choose(**dict({k: x}, **({"target": None} if k == "disk" else {}))), c.get(k) is x, icon="disk"); b.set_sensitive(not why); return b
        def text(words, kind="dim"): return label(words, kind, wrap=True, chars=30)
        fresh = self.button("", search, "icon", self.icon("view-refresh", 16)); fresh.set_tooltip_text("Neu suchen")
        one = self.step_card(1, {"clone": "Alte Festplatte", "undelete": "Hier suchen"}.get(key, "Festplatte"), not d, bool(d), fresh); self.hero(one, "hero1", "disk")
        if not self.disks: one.pack_start(text("Keine Festplatte gefunden. Bitte anschließen und neu suchen.", "warntext"), False, False, 0)
        for x in self.disks: one.pack_start(disk_item(x, "disk"), False, False, 0)
        options, name = {"undelete": ([(k, n, t) for (k, (n, _)), t in zip(core.SEARCH.items(), ("Schneller, für Kameras und Handykarten.", "Auch Dokumente, Musik und Archive."))], "Was wird gesucht?"),
                         "erase": ([(False, "Einmal überschreiben", "Reicht nach heutigem Stand. Danach Stichproben."), (True, "Besonders gründlich", "Zwei Durchgänge, danach wird alles geprüft. Dauert etwa dreimal so lang.")], "Verfahren"),
                         "virus": ([(False, "Typische Orte", "Downloads, Schreibtisch, Dokumente, Programmdaten."), (True, "Ganze Festplatte", "Gründlicher, kann Stunden dauern.")], "Umfang")}.get(key, ([], "Prüfung"))
        if options and c.get("option") not in [o for o, _, _ in options]: c["option"] = options[0][0]
        two = self.step_card(2, {"clone": "Neue Festplatte", "undelete": "Ziel"}.get(key, name), bool(d) and key in ("clone", "undelete") and not c.get("target"), bool(d) and (key not in ("clone", "undelete") or bool(c.get("target")))); ready = bool(d)
        if key == "clone":
            if not d: self.empty(two, "clone", "Wähle zuerst die alte Festplatte.")
            for x in self.disks if d else ():
                if x is not d: two.pack_start(disk_item(x, "target", core.Clone.problem(d, x)), False, False, 0)
            if d and len(self.disks) < 2: two.pack_start(text("Bitte die neue Festplatte anschließen und neu suchen.", "warntext"), False, False, 0)
            if d and c.get("target") and c["target"].bytes - d.bytes > 5e9:
                if "grow" not in c: c["grow"] = True
                two.pack_start(label("Nach dem Klonen", "name"), False, False, 0)
                two.pack_start(self.switch("Freien Platz der neuen Festplatte nutzen", c["grow"], lambda on: c.update(grow=on)), False, False, 0)
                two.pack_start(text("Die große Datenpartition wird danach auf die volle Größe der neuen Festplatte vergrößert. Partitionen werden nicht verschoben."), False, False, 0)
            two.pack_end(text("Alles, was auf der neuen Festplatte ist, wird überschrieben.", "warntext"), False, False, 0); ready = bool(d and c.get("target"))
        if key == "undelete":
            usable, hints = core.targets(self.disks, d) if d else ([], []); old = [t for t in usable if c.get("target") and t.path == c["target"].path]; c["target"] = old[0] if old else usable[0] if len(usable) == 1 else None; ready = bool(c["target"])
            if not d: two.pack_start(text("Wähle zuerst, wo gesucht werden soll."), False, False, 0)
            for t in usable: two.pack_start(self.item(t.label or t.disk.name, f"{t.disk.name} · {core.size(t.bytes)} · {core.WRITABLE[t.fstype]}", lambda t=t: choose(target=t), t is c["target"], icon="saved"), False, False, 0)
            if d and not usable: two.pack_start(text("Bitte eine Zielfestplatte im Format ExFAT anschließen und neu suchen.", "warntext"), False, False, 0)
            for h in hints: two.pack_start(text(h), False, False, 0)
            two.pack_start(label(name, "name"), False, False, 0)
        for value, title, detail in options: two.pack_start(self.item(title, detail, lambda v=value: choose(option=v), c["option"] == value), False, False, 0)
        if key == "windows": self.empty(two, "windows", "Geprüft werden Festplatte, Dateisystem, Windows-Dateien, Startbereich und der Eintrag im Rechner. Danach siehst du, was sich reparieren lässt.")
        if key == "virus": two.pack_end(text("Geht auch ohne Internet. Mit Internet wird die Virenliste vorher aktualisiert. APFS vom Mac geht nicht."), False, False, 0)
        verb, icon, style = {"clone": ("Klonen starten …", "media-playback-start", "go"), "erase": ("Endgültig löschen …", "user-trash", "stop"), "undelete": ("Suche starten", "system-search", "go"), "virus": ("Scan starten", "media-playback-start", "go"), "windows": ("Untersuchen", "system-search", "go")}[key]
        three = self.step_card(3, "Start", ready); begin = lambda: self.begin_tool(key); go = self.button(verb, begin, style, icon=icon); go.set_sensitive(ready); goal = c.get("target"); chosen = next((n for v, n, _ in options if v == c.get("option")), "")
        self.summary(three, ("Festplatte" if key != "clone" else "Von", d.name if d else ""), *([("Nach", (goal.label or goal.disk.name if key == "undelete" else goal.name) if goal else "")] if key in ("clone", "undelete") else []), *([(name if name != "Was wird gesucht?" else "Suche", chosen)] if options else []))
        self.launch(three, lambda: go.get_sensitive() and begin(), go, "Unter diesem Namen findest du den Bericht in OS Studio.")
        self.fill([one, two, three]); self.shown()
    def title_field(self, box, done):
        box.pack_start(label("Auftragsnummer oder Name", "name"), False, False, 0); e = self.entry = Gtk.Entry(); e.set_max_length(60); e.set_width_chars(8); e.set_text(self.title_text); e.set_placeholder_text("z. B. 4711")
        e.connect("changed", lambda w: setattr(self, "title_text", w.get_text())); e.connect("activate", lambda *_: done()); box.pack_start(e, False, False, 0)
    def allowed(self):
        """A name is there and nothing else is running."""
        self.title_text = self.title_text.strip()
        if self.busy(): self.message("Es läuft noch etwas anderes", "Bitte warten, bis der laufende Vorgang fertig ist."); return False
        if not self.title_text: self.message("Auftragsnummer fehlt", "Bitte eine Auftragsnummer oder einen Namen eingeben, damit du den Bericht in OS Studio wiederfindest."); self.entry.grab_focus(); return False
        return True
    def begin_tool(self, key):
        c = self.choice[key]; d, title = c["disk"], self.title_text.strip()
        if not self.allowed(): return
        if key == "undelete":
            if self.job: self.job = None
            self.source, self.target = d, c["target"]
            return self.begin(d, c["target"], "files", title, lambda _: False, lambda text: self.tool_page(key, text), lambda: None, None, c["option"])
        if key == "clone" and not self.confirm(c["target"], f"Alles auf dieser Festplatte wird durch die Kopie von „{d.name}“ ersetzt.", "Überschreiben"): return
        if key == "erase" and not self.confirm(d, "Alle Daten darauf werden unwiederbringlich gelöscht.", "Löschen"): return
        if key == "virus" and not core.VirusScan.ready() and not self.ask("Virenscanner laden?", "Auf diesem Stick ist er noch nicht. ClamAV und die Virenliste werden aus dem Internet geladen, etwa 150 MB. Ein neu erstellter Stick bringt beides mit.", "Laden"): return
        self.run_task({"clone": lambda: core.Clone(d, c["target"], title, self.task_changed, c.get("grow", False)), "erase": lambda: core.Erase(d, c["option"], title, self.task_changed), "virus": lambda: core.VirusScan(d, c["option"], title, self.task_changed), "windows": lambda: core.Windows(d, title, self.task_changed)}[key]())
    def confirm(self, d, text, yes):
        """For everything that destroys data: shows exactly which disk, and the word has to be typed."""
        if self.remote: return False
        w, box = self.pane(yes)
        names = ", ".join(p.label for p in d.parts if p.label and p.label != "EFI"); box.pack_start(self.titled("erase", "red", label(f"„{d.name}“ wirklich überschreiben?", "h2", wrap=True), label(text, "sub", wrap=True, chars=46), size=46), False, False, 0)
        for name, value in (("Größe", core.size(d.bytes)), ("Seriennummer", d.serial or "unbekannt"), ("Anschluss", "USB" if d.usb else "eingebaut"), ("Inhalt", " · ".join(x for x in (d.formats, names) if x) or "leer oder unbekannt")): box.pack_start(self.fact_line(name, value), False, False, 0)
        entry = Gtk.Entry(); hint = label("Zum Bestätigen „löschen“ eintippen:", "name", wrap=True); good = lambda: entry.get_text().strip().casefold() in ("löschen", "loeschen", "loschen")
        go = self.button(yes, lambda: good() and w.response(1), "stop"); go.set_sensitive(False); entry.connect("changed", lambda *_: go.set_sensitive(good())); foot = row(self.px(10)); foot.set_halign(Gtk.Align.END); foot.pack_start(self.button("Abbrechen", lambda: w.response(0)), False, False, 0); foot.pack_start(go, False, False, 0)
        box.pack_start(hint, False, False, 0); box.pack_start(entry, False, False, 0); box.pack_start(foot, False, False, 0); w.show_all(); entry.grab_focus(); self.asking = True; self.asked = w; ok = w.run() == 1 and good(); self.asking = False; self.asked = None; w.destroy(); return ok and not self.remote
    def fact_line(self, name, value, width=186):
        line = row(self.px(14)); mark(line, True, "line"); left = label(name, "dim"); left.set_size_request(self.px(width), -1); left.set_valign(Gtk.Align.START); line.pack_start(left, False, False, 0); line.pack_start(label(str(value or "noch offen"), "name" if value else "dim", wrap=True, chars=60 if width > 100 else 22), True, True, 0); return line
    def run_task(self, task):
        self.task = task; self.section = task.kind; self.show_task(); task.start()
    def task_changed(self, task):
        if self.reporter: self.reporter.push(task.report, urgent=not task.active)
        if not task.active: self.work(lambda: self.keep(task), lambda *_: None)
        GLib.idle_add(self.update_task)
    def keep(self, task):
        """Without a connection the report waits on the stick until the next start with internet."""
        for _ in range(20):
            if task.report.get("synced"): return
            time.sleep(0.5)
        with self.saving: core.keep_report(task.report)
    LEVELS = {"good": "In Ordnung", "warning": "Auffällig", "bad": "Fehler", "unknown": "Nicht geprüft"}
    def show_task(self):
        t = self.task; self.section = t.kind; self.frame(); self.task_visit = self.visit; self.task_end = self.task_hand = self.warm_box = None; self.app_header(t.kind, " · ".join(x for x in (t.report["title"], t.disk.name if t.disk else "") if x))
        ring, self.task_ring = self.ring(200); self.task_step = label("", "h2", wrap=True, xalign=0.5, chars=34); self.task_left = label("", "dim", xalign=0.5); box = column(self.px(14)); mark(box, True, "card"); mark(box, True, "active"); self.task_card = box; inner = column(self.px(14)); inner.set_valign(Gtk.Align.CENTER)
        for w in (ring, self.task_step, self.task_left): inner.pack_start(w, False, False, 0)
        box.pack_start(inner, True, True, 0); self.task_list = column(0); self.task_extra = column(self.px(12)); right = column(self.px(14)); right.pack_start(self.task_extra, False, False, 0); right.pack_start(self.card(label("Ergebnis", "h2"), self.task_list), True, True, 0); self.task_extra.set_no_show_all(True)
        self.fill([box, right]); self.task_shown = None; self.shown(); self.update_task()
    def update_task(self):
        t = self.task; self.show_badge()
        if not t: return
        if self.section != t.kind or getattr(self, "task_visit", None) != self.visit or not self.task_card.get_parent(): return
        r = t.report; active = t.active; hand = active and t.kind == "test" and not t.automatic
        self.task_ring(1 if hand else r["progress"], "" if active and not hand else "done" if hand or r["state"] == "done" else "failed"); self.task_step.set_text(t.step if active else r["message"])
        speed = t.speed > 1 and active; self.task_left.set_text(f"{core.size(t.speed)}/s" + (f" · noch {core.duration(t.left)}" if t.left else "") if speed else f"noch {core.duration(t.left)}" if active and t.kind == "stress" and t.left else "")
        if t.kind == "stress": self.show_warmth(t)
        results = list(r["data"]["results"]); facts = [] if t.kind in ("test", "stress") else list(r["data"]["facts"])
        if (results, facts) != self.task_shown:
            self.task_shown = (results, facts); [w.destroy() for w in self.task_list.get_children()]
            for name, level, detail in results:
                line = row(self.px(12)); mark(line, True, "line"); text = column(self.px(2)); text.pack_start(label(name, "name"), False, False, 0); text.pack_start(label(detail, "dim", wrap=True, chars=52), False, False, 0); badge = label(self.LEVELS.get(level, ""), "badge", level); badge.set_valign(Gtk.Align.CENTER); line.pack_start(text, True, True, 0); line.pack_end(badge, False, False, 0); self.task_list.pack_start(line, False, False, 0)
            for name, value in facts: self.task_list.pack_start(self.fact_line(name, value), False, False, 0)
            if not results and not facts: self.task_list.pack_start(label("Kommt gleich …", "dim"), False, False, 0)
            self.task_list.show_all()
        if hand and self.task_hand is None: self.hand_tests()
        if self.task_end == active: return
        self.task_end = active; [w.destroy() for w in self.foot.get_children()]
        if active: self.foot.pack_start(self.button("Abbrechen", self.stop_task, icon="media-playback-stop"), False, False, 0)
        else:
            mark(self.task_card, False, "active"); mark(self.task_card, r["state"] == "done", "finished"); mark(self.task_card, r["state"] == "failed", "broken"); [w.destroy() for w in self.task_extra.get_children()]
            if t.kind == "virus" and t.found: self.task_extra.pack_start(self.card(label("Verdächtige Dateien (nur hier sichtbar)", "h2"), *[self.fact_line(n, p.replace(core.SOURCE_MOUNT + "/", "")) for n, p in t.found[:30]]), False, False, 0)
            if t.kind == "restore" and t.lost: self.task_extra.pack_start(self.card(label("Nicht kopiert (nur hier sichtbar)", "h2"), *[label(p, "dim", wrap=True, chars=60) for p in t.lost[:30]], *([label(f"und {len(t.lost) - 30} weitere", "dim")] if len(t.lost) > 30 else [])), False, False, 0)
            if t.kind == "stress": self.warm_box = None; self.show_warmth(t)
            if t.kind == "windows" and r["state"] == "done" and t.offers and not t.fixes: self.offer_repair(t)
            self.show_extra(); self.foot.pack_start(label("Der Bericht erscheint in OS Studio unter Werkstatt → Datenrettung.", "sub", wrap=True), False, False, 0); self.foot.pack_end(self.button("Fertig", self.close_task, "go"), False, False, 0)
        self.foot.show_all()
    def show_extra(self): self.task_extra.set_no_show_all(False); self.task_extra.show_all(); self.task_extra.set_visible(bool(self.task_extra.get_children()))
    def stop_task(self):
        t = self.task; extra = " Die Festplatte ist danach unvollständig und nicht benutzbar." if t.kind in ("clone", "erase") else ""
        if self.ask(f"„{t.name}“ abbrechen?", "Was schon kopiert ist, bleibt. Beim nächsten Mal geht es dort weiter." if t.kind == "restore" else "Der Bericht enthält dann nur die bisherige Zeit." if t.kind == "stress" else "Es geht danach nicht an derselben Stelle weiter." + extra, "Abbrechen", no="Weiterlaufen lassen") and t.active: t.stop()
    def close_task(self): kind = self.task.kind; self.task = None; self.title_text = ""; self.choice.pop(kind, None); self.go("home")
    def offer_repair(self, t):
        checks = []; box = self.card(label("Das lässt sich reparieren", "h2"))
        for k in t.offers:
            if k not in ("mbr", "sleep"): checks.append(k)
            box.pack_start(self.switch(core.Windows.FIXES[k], k in checks, lambda on, k=k: (checks.append if on else checks.remove)(k)), False, False, 0)
        def repair():
            fixes = [k for k in t.offers if k in checks]
            if fixes and not self.busy() and self.ask("Windows reparieren?", f"Dafür wird auf „{t.disk.name}“ geschrieben. Sind wichtige Daten darauf und die Festplatte ist auffällig, zuerst retten.", "Reparieren"): self.run_task(core.Windows(t.disk, t.report["title"], self.task_changed, fixes))
        box.pack_start(self.button("Ausgewähltes reparieren …", repair, "go"), False, False, 0); self.task_extra.pack_start(box, False, False, 0)

    # ---- hardware test and device profile
    def start_card(self, text, verb, begin):
        box = self.step_card(0, "Start", True); self.empty(box, self.section, APPS[self.section][2]); self.launch(box, begin, self.button(verb, begin, "go", icon="media-playback-start"), text); return box
    def intake_page(self):
        self.section = "intake"; self.frame(); self.app_header("intake", "Steckbrief, Schnelltest und der Zustand jeder Festplatte – in einem Bericht. Zeigt schwarz auf weiß, was bei der Annahme schon defekt war. Läuft von allein, nichts wird verändert.")
        def begin():
            if not self.allowed(): return
            title = self.title_text; self.waiting("Annahme-Check wird vorbereitet …", dock=False); self.preparing = True
            def ready(found, error):
                self.preparing = False
                if error: self.go("intake"); self.message("Nicht möglich", error); return
                self.disks, self.facts = found; self.run_task(core.Intake(title, self.task_changed, self.facts, self.disks))
            def look(): disks = core.disks(); return disks, core.profile(disks, self.health)
            self.work(look, ready)
        names = (("intake", "accent", "Steckbrief", "Modell, Prozessor, Speicher, Seriennummer"), ("disk", "accent", "Festplatten", "Zustand (SMART) und Lesetempo jeder Platte"), ("test", "accent", "Schnelltest", "Speicher, Prozessor, Akku und Anschlüsse"))
        self.fill([self.card(label("Das wird geprüft", "h2"), *[self.titled(*x, chars=44) for x in names], spacing=18), self.start_card("Etwa eine Minute. Der Bericht erscheint in OS Studio und lässt sich dort als PDF sichern.", "Annahme-Check starten", begin)]); self.shown()
    def test_page(self):
        self.section = "test"; self.frame(); self.app_header("test", "Etwa zwei Minuten von allein, danach drei kurze Prüfungen von Hand.")
        def begin():
            if not self.allowed(): return
            title = self.title_text; self.waiting("Test wird vorbereitet …", dock=False); self.preparing = True
            def ready(found, error):
                self.preparing = False
                if error: self.go("test"); self.message("Test nicht möglich", error); return
                self.disks, self.facts = found; self.run_task(core.HardwareTest(title, self.task_changed, self.facts, self.disks))
            def look(): disks = core.disks(); return disks, core.profile(disks, self.health)
            self.work(look, ready)
        names = (("disk", "accent", "Arbeitsspeicher, Prozessor, Festplatten", "Mit Last, Temperatur und Lesetempo"), ("test", "accent", "Akku und Anschlüsse", "Kapazität, Ladezyklen, WLAN, Bluetooth, Kamera"), ("input-keyboard", "accent", "Tastatur", "Jede Taste einmal drücken"), ("video-display", "accent", "Bildschirm", "Fünf Farben auf Pixelfehler ansehen"), ("audio-volume-high", "accent", "Ton", "Links und rechts anhören"))
        self.fill([self.card(label("Das wird geprüft", "h2"), *[self.titled(*x, chars=44) for x in names], spacing=18), self.start_card("Der Bericht erscheint in OS Studio und lässt sich dort als PDF sichern.", "Test starten", begin)]); self.shown()
    # ---- test under load
    HOURS = ((900, "15 Minuten", "Kurzer Blick auf Kühlung und Stabilität."), (3600, "1 Stunde", "Für den Anfang meistens genug."), (4 * 3600, "4 Stunden", "Wenn der Rechner nur ab und zu abstürzt."), (12 * 3600, "Über Nacht", "12 Stunden, findet auch seltene Fehler."))
    def stress_page(self):
        self.section = "stress"; self.frame(); self.app_header("stress", "Lastet Prozessor und Speicher abwechselnd und zusammen voll aus. Auf den Festplatten wird nichts verändert."); c = self.choice.setdefault("stress", {"seconds": 3600})
        one = self.step_card(1, "Dauer", False, True)
        for seconds, name, detail in self.HOURS: one.pack_start(self.item(name, detail, lambda s=seconds: (c.update(seconds=s), self.stress_page()), c["seconds"] == seconds), False, False, 0)
        def begin():
            if not self.allowed(): return
            title = self.title_text; self.waiting("Test wird vorbereitet …", dock=False); self.preparing = True
            def note(report):
                with self.saving: core.keep_report(report)
            def ready(found, error):
                self.preparing = False
                if error: self.go("stress"); self.message("Test nicht möglich", error); return
                self.disks, self.facts = found; self.run_task(core.Stress(title, self.task_changed, list(self.facts), c["seconds"], note))
            def look(): disks = core.disks(); return disks, core.profile(disks, self.health)
            self.work(look, ready)
        two = self.step_card(2, "Start", True); self.launch(two, begin, self.button("Test starten", begin, "go", icon="media-playback-start"), "Unter diesem Namen findest du den Bericht in OS Studio."); two.set_spacing(self.px(16))
        for icon, color, title, text in (("battery-full-charging", "accent", "Netzteil anschließen", "Lüfter frei lassen, der Rechner wird warm und laut."), ("media-removable", "accent", "Stick stecken lassen", "Stürzt der Rechner ab, einfach wieder vom Stick starten. Dann steht im Bericht, nach welcher Zeit es passiert ist.")): two.pack_start(self.titled(icon, color, title, text, chars=44), False, False, 0)
        self.fill([one, two]); self.shown()
    def show_warmth(self, t):
        """Curve of the temperature, drawn anew every few seconds."""
        now = time.monotonic()
        if len(t.warm) < 2 or self.warm_box and now - self.warm_at < 5: return
        self.warm_at = now; c = COLORS[self.settings["theme"]]; end = max(60, t.warm[-1][0]); step = max(1, len(t.warm) // 240); points = t.warm[::step] + [t.warm[-1]]; w, h = self.half, 150
        x, y = lambda s: 34 + (w - 40) * s / end, lambda d: 8 + (h - 16) * (1 - (min(110, max(20, d)) - 20) / 90); line = " ".join(f"{x(s):.1f},{y(d):.1f}" for s, d in points)
        marks = "".join(f'<path d="M34 {y(d):.1f}H{w - 6}" stroke="{c["red"] if d == 95 else c["line"]}" stroke-width="1"{" stroke-dasharray=" + chr(34) + "4 4" + chr(34) if d == 95 else ""}/><text x="28" y="{y(d) + 3.5:.1f}" font-size="10" font-family="sans-serif" text-anchor="end" fill="{c["dim"]}">{d}</text>' for d in (30, 60, 95))
        picture = self.drawing(w, h, f'{marks}<polygon points="{x(points[0][0]):.1f},{h - 8} {line} {x(points[-1][0]):.1f},{h - 8}" fill="{c["orange"]}" fill-opacity=".16"/><polyline points="{line}" fill="none" stroke="{c["orange"]}" stroke-width="2.2" stroke-linejoin="round"/>')
        [k.destroy() for k in self.task_extra.get_children() if k is self.warm_box]
        self.warm_box = self.card(label(f"Temperatur · {t.warm[-1][1]} °C", "h2"), picture, label(f"Höchstens {max(d for _, d in t.warm)} °C in {core.span(t.warm[-1][0])}", "dim")); self.task_extra.pack_start(self.warm_box, False, False, 0); self.show_extra()

    # ---- rescued files onto the new computer
    def restore_page(self, error=None):
        self.section = "restore"; self.frame(); c = self.choice.setdefault("restore", {}); visit = self.visit; again = lambda: self.section == "restore" and visit == self.visit and self.restore_page()
        self.app_header("restore", "Kopiert Bilder, Dokumente und mehr in die passenden Ordner. Auf dem neuen Rechner wird nichts ersetzt oder gelöscht.")
        if error: self.add_all(self.note(error))
        def load(name, key, action):
            """Reads in the background, one after the other; the result stays until the next search."""
            if c.get("reading") or (name, key) in c: return c.get((name, key))
            c["reading"] = True
            def done(result, problem): c["reading"] = False; c[(name, key)] = (result, problem); self.section == "restore" and not (self.task and self.task.active) and self.restore_page()
            self.work(action, done); return None
        def search(): self.choice["restore"] = {}; self.restore_page()
        def text(words, kind="dim"): return label(words, kind, wrap=True, chars=30)
        def wait(box, words): line = row(self.px(10)); spin = Gtk.Spinner(); spin.start(); line.pack_start(spin, False, False, 0); line.pack_start(text(words), True, True, 0); box.pack_start(line, False, False, 0)
        def choose(**new): c.update(new); self.restore_page()
        fresh = self.button("", search, "icon", self.icon("view-refresh", 16)); fresh.set_tooltip_text("Neu suchen"); fresh.set_sensitive(not c.get("reading"))
        def read(): here = core.disks(); return here, core.earlier(here)
        found = load("all", "", read); items = found[0][1] if found and found[0] else []
        if found and found[0]: self.disks = found[0][0]
        if c.get("wish"): c["rescue"] = next((x for x in items if x["key"] == c["wish"]), None); c.pop("wish") if found else None
        x = c.get("rescue"); one = self.step_card(1, "Gerettete Daten", not x, bool(x), fresh)
        if not found: wait(one, "Rettungen werden gesucht …")
        elif found[1]: one.pack_start(text(found[1], "warntext"), False, False, 0)
        elif not items: self.empty(one, "saved", "Keine Rettung gefunden. Bitte die Festplatte mit den geretteten Daten anschließen und neu suchen.")
        for i in items if found else (): t = time.localtime(i["started"]); one.pack_start(self.item(i["title"] or i["disk"], f"{i['disk']} · {core.size(i['bytes'])} · {t.tm_mday}. {MONTHS[t.tm_mon - 1]} {t.tm_year}", lambda i=i: choose(rescue=i, wanted=None, groups=None, title=self.title_text or self.set_title(i["title"])), x is i, icon="saved"), False, False, 0)
        people = load("people", x["key"], lambda: core.owners(x["part"], x["key"])) if x and found else None; owners = people[0] or [] if people else []
        if x and not people: wait(one, "Dateien werden angesehen …")
        elif people and people[1]: one.pack_start(text(people[1], "warntext"), False, False, 0)
        if owners and c.get("wanted") is None: c["wanted"] = {next((o for o in owners if o["groups"]), owners[0])["id"]}
        if len(owners) > 1:
            one.pack_start(label("Wessen Dateien?", "name"), False, False, 0)
            for o in owners: one.pack_start(self.switch(o["name"], o["id"] in c["wanted"], lambda on, o=o: (c["wanted"].symmetric_difference_update({o["id"]}), choose(groups=None))), False, False, 0)
        # the new computer
        d = c.get("disk"); only = (c.get(("homes", d.path)) or (None,))[0] if d and x else None
        if only and len(only) == 1 and not c.get("place"): c["place"] = only[0]
        two = self.step_card(2, "Neuer Rechner", bool(owners) and not c.get("place"), bool(c.get("place")))
        if not x: self.empty(two, "restore", "Wähle zuerst die geretteten Daten.")
        for k in self.disks if x and found else ():
            why = core.Restore.problem(k, x["part"]); detail = " · ".join(y for y in (core.size(k.bytes), "USB" if k.usb else "eingebaut", k.formats) if y); b = self.item(k.name, f"{detail}\n{why}" if why else detail, lambda k=k: choose(disk=k, place=None), k is d, icon="disk"); b.set_sensitive(not why); two.pack_start(b, False, False, 0)
        homes = load("homes", d.path, lambda: core.new_homes(d)) if d and x and people else None; shut = d and any(p.fstype in core.LOCKS for p in d.parts); places = homes[0] or [] if homes else []
        if d and x and not homes: wait(two, "Benutzer werden gesucht …")
        elif homes and homes[1]: two.pack_start(text(homes[1], "warntext"), False, False, 0)
        elif homes and shut:
            def opened():
                def opening(secret, done): self.work(lambda: self.open_locks(d, secret), done)
                if not self.remote and self.secret_dialog(d.name, "dialog-password", "Das Laufwerk ist verschlüsselt. Bei Windows den BitLocker-Wiederherstellungsschlüssel eingeben. Er wird nicht gespeichert.", "Schlüssel oder Passwort", "Öffnen", "Wird geöffnet, das kann etwas dauern …", opening): c.pop(("homes", d.path), None); choose(disk=next((k for k in self.disks if k.path == d.path), None), place=None)
            two.pack_start(text("Diese Festplatte ist verschlüsselt.", "warntext"), False, False, 0); two.pack_start(self.button("Mit Schlüssel öffnen …", opened, icon="dialog-password"), False, False, 0)
        elif homes and not places: two.pack_start(text("Kein Benutzer gefunden. Bitte zuerst Windows einrichten und einmal anmelden.", "warntext"), False, False, 0)
        if places: two.pack_start(label("Zu wem sollen die Dateien?", "name"), False, False, 0)
        for p in places: two.pack_start(self.item(p["name"], f"Benutzer in {p['system']}", lambda p=p: choose(place=p), p is c.get("place"), icon="profile"), False, False, 0)
        # what and start
        mine = [o for o in owners if o["id"] in (c.get("wanted") or ())]; offered = [(k, n) for k, n, _ in core.GROUPS if any(k in o["groups"] for o in mine)] + ([(core.REST, "Übrige Dateien")] if any(o["rest"] for o in mine) else [])
        if c.get("groups") is None and offered: c["groups"] = {k for k, _ in offered if k not in (core.REST, "downloads")} or {k for k, _ in offered}
        ready = lambda: bool(x and c.get("place") and c.get("groups") and mine and not c.get("reading")); three = self.step_card(3, "Was und Start", ready())
        for k, n in offered:
            three.pack_start(self.switch(n, k in c["groups"], lambda on, k=k: (c["groups"].symmetric_difference_update({k}), go.set_sensitive(ready()))), False, False, 0)
        if any(k == core.REST for k, _ in offered): three.pack_start(text("Übrige Dateien kommen in Dokumente → „Gerettete Daten“."), False, False, 0)
        def begin():
            if not ready() or not self.allowed(): return
            if self.ask("Dateien zurückspielen?", f"Sie kommen auf „{d.name}“ zu „{c['place']['name']}“. Gibt es dort schon eine andere Datei mit gleichem Namen, bekommt die neue den Zusatz „(gerettet)“.", "Zurückspielen"): self.run_task(core.Restore(x["part"], x["key"], d, c["place"], c["wanted"], c["groups"], self.title_text, self.task_changed))
        go = self.button("Zurückspielen …", begin, "go", icon="media-playback-start"); go.set_sensitive(ready()); self.launch(three, begin, go, "Programme und deren Einstellungen kommen nicht mit. E-Mail-Daten landen in einem eigenen Ordner.")
        if not offered: self.empty(three, "restore", "Hier wählst du gleich, welche Ordner mitkommen.")
        self.fill([one, two, three]); self.shown()
    # ---- a whole backup image onto a disk
    def backup_page(self, error=None):
        self.section = "backup"; self.frame(); c = self.choice.setdefault("backup", {}); visit = self.visit
        self.app_header("backup", "Spielt eine früher angelegte Sicherung (ganzes Abbild) wieder auf eine Festplatte. Die Festplatte wird dabei vollständig überschrieben. Eine Sicherung legst du unter „Festplatte retten“ an („Ganze Festplatte“).")
        if error: self.add_all(self.note(error))
        def text(words, kind="dim"): return label(words, kind, wrap=True, chars=30)
        def choose(**new): c.update(new); self.backup_page()
        def search(): self.choice["backup"] = {}; self.backup_page()
        def wait(box, words): line = row(self.px(10)); spin = Gtk.Spinner(); spin.start(); line.pack_start(spin, False, False, 0); line.pack_start(text(words), True, True, 0); box.pack_start(line, False, False, 0)
        fresh = self.button("", search, "icon", self.icon("view-refresh", 16)); fresh.set_tooltip_text("Neu suchen"); fresh.set_sensitive(not c.get("reading"))
        if "items" not in c and not c.get("reading"):
            c["reading"] = True
            def done(result, error):
                c["reading"] = False; c["items"] = (result[1] if result else []); c["disks"] = (result[0] if result else []); c["error"] = error
                if self.section == "backup" and visit == self.visit: self.backup_page()
            self.work(lambda: (lambda h: (h, core.image_backups(h)))(core.disks()), done)
        items = c.get("items"); x = c.get("backup")
        if x and items is not None: x = c["backup"] = next((i for i in items if i["key"] == x["key"]), None)
        one = self.step_card(1, "Sicherung", not x, bool(x), fresh)
        if items is None: wait(one, "Sicherungen werden gesucht …")
        elif c.get("error"): one.pack_start(text(c["error"], "warntext"), False, False, 0)
        elif not items: self.empty(one, "saved", "Keine Sicherung gefunden. Bitte die Festplatte mit dem Abbild anschließen und neu suchen.")
        for i in items or []:
            t = time.localtime(i["started"]); badge = None if i["complete"] else label("unvollständig", "badge", "warning")
            one.pack_start(self.item(i["title"] or i["disk"], f"{i['disk']} · {core.size(i['disk_bytes'])} · {t.tm_mday}. {MONTHS[t.tm_mon - 1]} {t.tm_year} · auf „{i['target']}“", lambda i=i: choose(backup=i, disk=None), x is i, badge, icon="saved"), False, False, 0)
        disks = c.get("disks") or []
        two = self.step_card(2, "Ziel-Festplatte", bool(x) and not c.get("disk"), bool(c.get("disk")))
        if not x: self.empty(two, "disk", "Wähle zuerst die Sicherung.")
        for k in disks if x else ():
            why = core.WriteImage.problem(k, x["part"], x["disk_bytes"]); detail = " · ".join(y for y in (core.size(k.bytes), "USB" if k.usb else "eingebaut", k.formats) if y)
            b = self.item(k.name, f"{detail}\n{why}" if why else detail, lambda k=k: choose(disk=k), k is c.get("disk"), icon="disk"); b.set_sensitive(not why); two.pack_start(b, False, False, 0)
        if x and not disks: two.pack_start(text("Keine andere Festplatte gefunden. Bitte die Ziel-Festplatte anschließen und neu suchen.", "warntext"), False, False, 0)
        if x: two.pack_end(text("Alles, was auf der Ziel-Festplatte ist, wird überschrieben.", "warntext"), False, False, 0)
        ready = bool(x and c.get("disk")); three = self.step_card(3, "Start", ready)
        self.summary(three, ("Sicherung", (x["title"] or x["disk"]) if x else ""), ("Auf", c["disk"].name if c.get("disk") else ""))
        def begin():
            if not ready or not self.allowed(): return
            if self.confirm(c["disk"], f"Alles auf dieser Festplatte wird durch die Sicherung „{x['title'] or x['disk']}“ ersetzt.", "Überschreiben"): self.run_task(core.WriteImage(x["part"], x, c["disk"], self.title_text, self.task_changed))
        go = self.button("Zurückspielen …", begin, "stop", icon="media-playback-start"); go.set_sensitive(ready); self.launch(three, lambda: go.get_sensitive() and begin(), go, "Unter diesem Namen findest du den Bericht in OS Studio.")
        self.fill([one, two, three]); self.shown()
    # ---- resetting a local Windows password
    def password_page(self, error=None):
        self.section = "password"; self.frame(); c = self.choice.setdefault("password", {}); visit = self.visit
        self.app_header("password", "Setzt das Passwort eines lokalen Windows-Kontos zurück, wenn es der Kunde vergessen hat. Nur mit seinem Einverständnis. Microsoft-Konten gehen so nicht – die lassen sich nur online zurücksetzen.")
        if error: self.add_all(self.note(error))
        def text(words, kind="dim"): return label(words, kind, wrap=True, chars=30)
        def choose(**new): c.update(new); self.password_page()
        def search(): self.choice["password"] = {}; self.password_page()
        def wait(box, words): line = row(self.px(10)); spin = Gtk.Spinner(); spin.start(); line.pack_start(spin, False, False, 0); line.pack_start(text(words), True, True, 0); box.pack_start(line, False, False, 0)
        fresh = self.button("", search, "icon", self.icon("view-refresh", 16)); fresh.set_tooltip_text("Neu suchen"); fresh.set_sensitive(not c.get("reading"))
        if "disks" not in c and not c.get("reading"):
            c["reading"] = True
            def found(disks, error):
                c["reading"] = False; c["disks"] = disks or []; c["error"] = error
                if self.section == "password" and visit == self.visit: self.password_page()
            self.work(core.disks, found)
        disks = c.get("disks"); d = c.get("disk")
        one = self.step_card(1, "Festplatte", not d, bool(d), fresh)
        if disks is None: wait(one, "Festplatten werden gesucht …")
        elif c.get("error"): one.pack_start(text(c["error"], "warntext"), False, False, 0)
        elif not disks: self.empty(one, "disk", "Keine Festplatte gefunden. Bitte anschließen und neu suchen.")
        for k in disks or []:
            windowsy = k.kind == "Windows"; detail = " · ".join(y for y in (core.size(k.bytes), "USB" if k.usb else "eingebaut", k.formats) if y); why = None if windowsy else "Kein Windows auf dieser Festplatte"
            b = self.item(k.name, f"{detail}\n{why}" if why else detail, lambda k=k: choose(disk=k, user=None, accounts=None, consent=False), k is d, icon="disk"); b.set_sensitive(windowsy); one.pack_start(b, False, False, 0)
        if d and c.get("accounts") is None and not c.get("reading_acc"):
            c["reading_acc"] = True
            def got(res, error):
                c["reading_acc"] = False; c["accounts"] = (res[1] if res else []); c["accounts_part"] = (res[0] if res else None); c["acc_error"] = error
                if self.section == "password" and visit == self.visit: self.password_page()
            self.work(lambda: core.windows_accounts(d), got)
        accounts = c.get("accounts")
        two = self.step_card(2, "Konto", bool(d) and not c.get("user"), bool(c.get("user")))
        if not d: self.empty(two, "windows", "Wähle zuerst die Festplatte mit Windows.")
        elif accounts is None: wait(two, "Windows-Konten werden gelesen …")
        elif c.get("acc_error"): two.pack_start(text(c["acc_error"], "warntext"), False, False, 0)
        elif not accounts: two.pack_start(text("Kein lokales Windows-Konto gefunden. Meldet sich der Kunde mit einem Microsoft-Konto an, geht das nur online über account.microsoft.com.", "warntext"), False, False, 0)
        for u in accounts or []:
            tag = " · ".join(y for y in ("Administrator" if u["admin"] else "", "deaktiviert" if u["disabled"] else "") if y) or "Benutzer"
            two.pack_start(self.item(u["name"], tag, lambda u=u: choose(user=u["name"]), c.get("user") == u["name"], icon="profile"), False, False, 0)
        if accounts: two.pack_end(text("Nur lokale Konten. Ein Microsoft-Konto erkennt man an der E-Mail-Adresse beim Anmelden.", "dim"), False, False, 0)
        ready = bool(d and c.get("user") and c.get("consent")); three = self.step_card(3, "Einverständnis & Start", ready)
        three.pack_start(self.switch("Der Kunde ist mit dem Zurücksetzen einverstanden", c.get("consent", False), lambda on: choose(consent=on)), False, False, 0)
        three.pack_start(text("Das Einverständnis wird im Bericht vermerkt. Das alte Passwort wird dabei geleert, nicht ausgelesen."), False, False, 0)
        self.summary(three, ("Festplatte", d.name if d else ""), ("Konto", c.get("user") or ""))
        def begin():
            if not ready or not self.allowed(): return
            if self.ask("Windows-Passwort zurücksetzen?", f"Das Passwort des Kontos „{c['user']}“ auf „{d.name}“ wird geleert. Danach kann sich der Kunde ohne Passwort anmelden und sofort ein neues vergeben.", "Zurücksetzen"): self.run_task(core.Password(d, c.get("accounts_part"), c["user"], self.title_text, self.task_changed))
        go = self.button("Passwort zurücksetzen …", begin, "stop", icon="media-playback-start"); go.set_sensitive(ready); self.launch(three, lambda: go.get_sensitive() and begin(), go, "Unter diesem Namen findest du den Bericht in OS Studio.")
        self.fill([one, two, three]); self.shown()
    def set_title(self, title): self.title_text = title; return title
    def hand_tests(self):
        self.task_hand = True; box = self.card(label("Von Hand prüfen", "h2"))
        for icon, color, name, text, verb, action in (("input-keyboard", "accent", "Tastatur", "Jede Taste einmal drücken.", "Testen", self.test_keys), ("video-display", "accent", "Bildschirm", "Fünf Farben, weiter mit Klick oder Taste.", "Ansehen", self.test_screen), ("audio-volume-high", "accent", "Ton", "Erst links, dann rechts.", "Abspielen", self.test_sound)): box.pack_start(self.titled(icon, color, name, text, self.button(verb, action)), False, False, 0)
        def finish():
            t = self.task; done = [x[0] for x in t.report["data"]["results"]]
            for name in ("Tastatur", "Bildschirm", "Ton"):
                if name not in done: t.add(name, "unknown", "Übersprungen")
            t.complete()
        box.pack_start(self.button("Test abschließen", finish, "go"), False, False, 0); self.task_extra.pack_start(box, False, False, 0); self.show_extra()
    def judged(self, name, question, detail, good, bad):
        self.go("test"); answer = self.dialog(question, detail, [("Nicht prüfen", None, "plain"), ("Nein, Fehler", False, "plain"), ("Ja", True, "go")], "dialog-information", "accent")
        if answer is not None and self.task and self.task.active: self.task.add(name, "good" if answer else "bad", good if answer else bad)
    def test_keys(self):
        self.section = "keys"; self.frame(dock=False); self.keytest = {}; self.add_all(self.titled("input-keyboard", "accent", label("Tastatur", "h1"), label("Drücke jede Taste einmal, sie wird grün. Fn meldet sich nie. Zum Beenden auf „Fertig“ klicken oder dreimal hintereinander esc drücken.", "sub", wrap=True, chars=90), size=54))
        board = Gtk.Grid(); board.set_row_spacing(self.px(6)); board.set_column_spacing(self.px(3)); board.set_column_homogeneous(True); board.set_halign(Gtk.Align.CENTER)
        for y, keys in enumerate(KEYS):
            x = 0
            for code, name, width in keys: cap = Gtk.Box(); mark(cap, True, "keycap"); cap.set_size_request(self.px(17 * width), self.px(46)); cap.pack_start(label(name, xalign=0.5), True, True, 0); board.attach(cap, x, y, width, 1); self.keytest[code] = cap; x += width
        self.key_hits, self.key_last = set(), []; self.key_count = label("", "h2", xalign=0.5); self.add_all(self.card(board), self.key_count); self.foot.pack_end(self.button("Fertig", self.keys_done, "go"), False, False, 0); self.shown()
    def key_pressed(self, _, event):
        if self.painting: self.painting(); return True
        if not self.keytest or self.remote: return False
        code = event.hardware_keycode; self.key_last = (self.key_last + [code])[-3:]
        if code in self.keytest: self.key_hits.add(code); mark(self.keytest[code], True, "hit"); self.key_count.set_text(f"{len(self.key_hits)} von {len(self.keytest)} Tasten")
        if self.key_last == [9, 9, 9]: self.keys_done()
        return True
    def keys_done(self):
        missing = [name for keys in KEYS for code, name, _ in keys if code not in self.key_hits]; count = len(self.keytest); self.keytest = None
        if not missing: self.task.add("Tastatur", "good", f"Alle {count} Tasten reagieren"); self.go("test"); return
        text = ", ".join(missing[:14]) + (f" und {len(missing) - 14} weitere" if len(missing) > 14 else ""); self.judged("Tastatur", "Funktionieren alle Tasten?", f"Nicht gedrückt oder ohne Reaktion: {text}. Manche Tastaturen haben nicht jede davon.", f"{count - len(missing)} von {count} Tasten geprüft", f"Ohne Reaktion: {text}")
    def test_screen(self):
        colors = ["red", "green", "blue", "white", "black"]; b = self.button("", lambda: self.painting and self.painting(), "paint"); self.over.add_overlay(b); at = [0]; mark(b, True, "paint-red"); b.show_all()
        def further():
            mark(b, False, "paint-" + colors[at[0]]); at[0] += 1
            if at[0] < len(colors): mark(b, True, "paint-" + colors[at[0]]); return
            self.painting = None; b.destroy(); GLib.idle_add(lambda: (self.judged("Bildschirm", "War das Bild in Ordnung?", "Keine Pixelfehler, Streifen, Flecken oder dunklen Stellen.", "Keine Auffälligkeiten", "Pixelfehler, Streifen oder Flecken"), False)[1])
        self.painting = further
    def test_sound(self):
        def done(played, _):
            if self.task and self.task.active and self.section == "test":
                if played: self.judged("Ton", "Hast du beide Töne gehört?", "Einen links und einen rechts.", "Links und rechts in Ordnung", "Ton fehlt oder ist gestört")
                else: self.task.add("Ton", "unknown", "Der Tonausgang wird hier nicht unterstützt")
        self.work(core.play_test_tone, done)
    def profile_page(self):
        self.section = "profile"; self.frame(); visit = self.visit; self.app_header("profile", "Damit musst du am Mac nichts abtippen. Persönliche Daten sind nicht dabei.")
        box = self.card(label("Dieser Rechner", "h2")); lines = column(0); box.pack_start(lines, False, False, 0)
        def show():
            [w.destroy() for w in lines.get_children()]
            for name, value in self.facts: lines.pack_start(self.fact_line(name, value), False, False, 0)
            if not self.facts: lines.pack_start(label("Wird ermittelt …", "dim"), False, False, 0)
            lines.show_all()
        def begin():
            if self.facts and self.allowed(): self.run_task(core.Profile(self.title_text, self.task_changed, self.facts))
        def known(facts, _):
            if facts: self.facts = facts
            if visit == self.visit: show()
        show(); self.fill([box, self.start_card("Ist der Rechner in OS Studio einem Standort zugeordnet, steht der Steckbrief dort auch ohne diesen Schritt.", "In die Werkstatt übernehmen", begin)]); self.shown()
        if not self.busy(): self.work(lambda: core.profile(core.disks(), self.health), known)

    # ---------------------------------------------------------------- power
    def power_off(self, restart=False):
        verb = "neu starten" if restart else "ausschalten"; running = self.busy(); task = self.task if self.task and self.task.active else None
        if not self.ask(f"Rechner {verb}?", f"„{task.name}“ läuft noch und wird abgebrochen." + (" Die Festplatte ist dann unvollständig." if task.kind in ("clone", "erase") else "") if task else "Es läuft noch eine Rettung. Sie wird angehalten und kann später fortgesetzt werden." if running else "Vorher wird alles gesichert.", verb[0].upper() + verb[1:], power=True): return
        self.end(restart)
    def end(self, restart):
        job = self.job
        def end():
            task = self.task
            if task and task.active:
                task.stop(); limit = time.monotonic() + 30
                while task.active and time.monotonic() < limit: time.sleep(0.5)
            if job and job.active:
                job.stop()
                while job.active: time.sleep(0.5)
            if job: job.target.unmount()
            deadline = time.monotonic() + 8
            while self.reporter and self.reporter.pending and time.monotonic() < deadline: time.sleep(0.3)
            with self.saving: core.run("sync", timeout=120)
            core.blank_console()
            core.run("systemctl", "reboot" if restart else "poweroff", "--force")     # everything is saved and unmounted, do not wait for the session
        self.section = "off"; self.uncover(); self.waiting("Wird neu gestartet …" if restart else "Wird ausgeschaltet …", dock=False); self.work(end, lambda *_: None)


if __name__ == "__main__":
    for cmd in (("xset", "s", "off"), ("xset", "-dpms"), ("timedatectl", "set-timezone", "Europe/Berlin"), ("timedatectl", "set-ntp", "true")): core.run(*cmd, timeout=15)
    time.tzset()
    App(); Gtk.main()
