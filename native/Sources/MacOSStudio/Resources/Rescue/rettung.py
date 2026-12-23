#!/usr/bin/env python3
"""OSStudio Revive – full-screen program of the rescue stick. Setup assistant, then: choose disk, choose target, rescue."""
import os, re, sys, threading, time, traceback
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import rettung_core as core
import gi
gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GdkPixbuf, GLib, Gtk, Pango

# Same colours as OS Studio on the Mac.
COLORS = {
    "dark": dict(window="#323232", bar="#3a3b3d", card="#1e2124", hover="#262a2e", line="#3c3f42", text="#e9e9ea", dim="#a3a4a6", field="#2b2e31", plain="#4a4d50", plainhover="#565a5d", dock="#2b2d2f", dockline="#4b4d50",
                 accent="#0a84ff", green="#30d158", orange="#ff9f0a", red="#ff453a", purple="#bf5af2", teal="#64d2ff"),
    "light": dict(window="#ececec", bar="#e0e0e1", card="#ffffff", hover="#f6f9fd", line="#d9d9dc", text="#1d1d1f", dim="#66666c", field="#ffffff", plain="#dcdce0", plainhover="#d0d0d5", dock="#f8f8f9", dockline="#cfcfd3",
                  accent="#007aff", green="#1f8f3d", orange="#b25e00", red="#d70015", purple="#8944ab", teal="#0071a4"),
}
CSS = """
* { font-family: "Adwaita Sans", "DejaVu Sans", sans-serif; font-size: 14px; -gtk-icon-shadow: none; text-shadow: none; }
window { background-color: @window; color: @text; background-image: radial-gradient(circle at 12% 0%, alpha(@accent, .17), alpha(@accent, 0) 46%), radial-gradient(circle at 92% 88%, alpha(@purple, .15), alpha(@purple, 0) 44%); }
.page, viewport, scrolledwindow { background: transparent; color: @text; }
@keyframes appear { from { opacity: 0; } to { opacity: 1; } }
.brand { font-size: 34px; font-weight: 700; }
.stepchip { background: alpha(@accent, .18); border-radius: 999px; padding: 6px 12px; font-size: 11.5px; font-weight: 600; } .stepchip label, .stepchip image { color: @accent; }
.stepchip.done { background: alpha(@green, .18); } .stepchip.done label, .stepchip.done image { color: @green; } .stepdash { background: alpha(@green, .5); border-radius: 1px; }
.sheet { background: alpha(@bar, .72); border: 1px solid @dockline; border-radius: 22px; box-shadow: 0 18px 50px alpha(black, .45); }
.side { border-radius: 21px 0 0 21px; padding: 30px 26px; background: radial-gradient(circle at 15% 0%, alpha(#64d2ff, .55), alpha(#64d2ff, 0) 60%), radial-gradient(circle at 100% 100%, alpha(#bf5af2, .85), alpha(#bf5af2, 0) 75%), linear-gradient(to bottom, #1769e0, #3a2f9c); }
.side label, .side image { color: white; } .side .faint { color: alpha(white, .72); font-size: 13px; } .side .title { font-size: 21px; font-weight: 700; }
.stage { border-radius: 11px; padding: 9px 11px; } .stage label { font-size: 14px; font-weight: 600; color: alpha(white, .66); }
.stage.on { background: alpha(white, .20); } .stage.on label, .stage.done label { color: white; }
.stagedot { border-radius: 999px; background: alpha(white, .16); } .stage.on .stagedot { background: white; } .stage.on .stagedot image { color: #1f5fd6; } .stage.done .stagedot { background: #30d158; }
.track { background: alpha(white, .22); border-radius: 999px; } .trackfill { background: white; border-radius: 999px; }
.section { font-size: 13px; font-weight: 600; color: @dim; }
.key { background: linear-gradient(to bottom, alpha(@text, .16), alpha(@text, .07)); border: 1px solid alpha(@text, .16); border-bottom: 2px solid alpha(@text, .22); border-radius: 7px; } .key label { font-size: 12px; font-weight: 700; }
button.item.on .key { background: @accent; border-color: shade(@accent, .8); } button.item.on .key label { color: white; }
.fresh { animation: appear 260ms ease-out; }
label { color: @text; }
.topbar { background: alpha(@bar, .82); border-bottom: 1px solid alpha(black, .22); padding: 5px 14px; }
.topbar label { font-size: 13px; font-weight: 600; color: @dim; }
.licence { font-size: 10px; font-weight: 500; color: alpha(@dim, .7); }
.dock { background: alpha(@dock, .92); border: 1px solid @dockline; border-radius: 24px; padding: 6px 10px; box-shadow: 0 5px 18px alpha(black, .34); }
.dockbadge { background: #636366; border-radius: 999px; padding: 1px 6px; font-size: 10px; font-weight: 700; color: white; }
.dockline { background: @dockline; }
.point { background: @accent; border-radius: 999px; }
.point.off { background: transparent; }
popover.bubble { background: black; border: none; border-radius: 9px; padding: 5px 12px; box-shadow: none; }
popover.bubble label { color: white; font-weight: 700; font-size: 13px; }
button { background-image: none; box-shadow: none; border: none; outline: none; -gtk-outline-radius: 10px; }
button:focus { outline: 2px solid alpha(@accent, .55); outline-offset: -2px; }
button.dockitem { background: transparent; border-radius: 10px; padding: 8px; transition: all 150ms ease-out; } button.dockitem image { color: @accent; transition: all 150ms ease-out; }
button.dockitem:hover image { -gtk-icon-transform: scale(1.18); }
button.dockitem:hover { background: alpha(@text, .08); }
button.dockitem.on { background: linear-gradient(to bottom, shade(@accent, 1.22), @accent); box-shadow: 0 2px 9px alpha(@accent, .50); } button.dockitem.on image { color: white; }
.h1 { font-size: 28px; font-weight: 700; } .h2 { font-size: 15px; font-weight: 700; }
.sub { font-size: 14px; color: @dim; } .dim { font-size: 13px; color: @dim; }
.name { font-size: 14px; font-weight: 600; }
.card { background: @card; border: 1px solid @line; border-radius: 14px; padding: 16px; box-shadow: 0 3px 10px alpha(black, .16); transition: all 170ms ease-out; }
.clock { font-size: 28px; font-weight: 300; }
button.card:hover { background: @hover; border-color: alpha(@accent, .6); box-shadow: 0 6px 18px alpha(black, .28); } button.card.on { border: 2px solid @accent; padding: 15px; background: mix(@card, @accent, .13); }
.card.active { background: linear-gradient(to bottom right, mix(@card, @accent, .20), mix(@card, @accent, .07)); border-color: alpha(@accent, .40); }
.card.finished { background: linear-gradient(to bottom right, mix(@card, @green, .20), mix(@card, @green, .06)); border-color: alpha(@green, .45); }
button.item { transition: all 150ms ease-out; background: alpha(@text, .05); border: 1px solid transparent; border-radius: 10px; padding: 10px; } button.item:hover { background: alpha(@text, .09); }
button.item.on { background: alpha(@accent, .18); border-color: @accent; }
.pill { background: alpha(@dim, .16); color: @dim; border-radius: 999px; padding: 3px 11px; font-size: 12px; font-weight: 700; }
.pill.active { background: alpha(@accent, .18); color: @accent; }
.hero1 { border-radius: 10px; background: linear-gradient(to bottom right, alpha(@orange, .26), alpha(#ff375f, .20), alpha(@purple, .28)); } .hero1 image { color: @text; }
.hero2 { border-radius: 10px; background: alpha(@accent, .14); } .hero2 image { color: @accent; }
.warntext { color: @orange; font-size: 13px; } .chevron { color: @dim; }
button.icon { background: transparent; border-radius: 8px; padding: 5px; } button.icon image { color: @accent; } button.icon:hover { background: alpha(@text, .08); }
button.card:disabled { opacity: .5; }
.tile { border-radius: 9px; }
.tile-accent { background: linear-gradient(to bottom right, alpha(@accent, .34), alpha(@accent, .13)); border: 1px solid alpha(@accent, .22); } .tile-accent image { color: @accent; }
.tile-green { background: linear-gradient(to bottom right, alpha(@green, .34), alpha(@green, .13)); border: 1px solid alpha(@green, .22); } .tile-green image { color: @green; }
.tile-orange { background: linear-gradient(to bottom right, alpha(@orange, .34), alpha(@orange, .13)); border: 1px solid alpha(@orange, .22); } .tile-orange image { color: @orange; }
.tile-red { background: linear-gradient(to bottom right, alpha(@red, .34), alpha(@red, .13)); border: 1px solid alpha(@red, .22); } .tile-red image { color: @red; }
.tile-purple { background: linear-gradient(to bottom right, alpha(@purple, .34), alpha(@purple, .13)); border: 1px solid alpha(@purple, .22); } .tile-purple image { color: @purple; }
.tile-teal { background: linear-gradient(to bottom right, alpha(@teal, .34), alpha(@teal, .13)); border: 1px solid alpha(@teal, .22); } .tile-teal image { color: @teal; }
.badge { border-radius: 999px; padding: 3px 11px; font-weight: 600; font-size: 12px; }
.good { background: alpha(@green, .17); color: @green; } .warning { background: alpha(@orange, .17); color: @orange; }
.bad { background: alpha(@red, .17); color: @red; } .unknown { background: alpha(@dim, .17); color: @dim; }
.note { background: alpha(@orange, .10); border: 1px solid alpha(@orange, .30); border-radius: 14px; padding: 14px 16px; }
.note image { color: @orange; }
button.go { background: linear-gradient(to bottom, shade(@accent, 1.18), @accent); box-shadow: 0 2px 9px alpha(@accent, .38); transition: all 150ms ease-out; border-radius: 8px; padding: 9px 20px; }
button.go label { color: white; font-size: 14px; font-weight: 600; } button.go image { color: white; }
button.go:hover { background: linear-gradient(to bottom, shade(@accent, 1.30), shade(@accent, 1.10)); box-shadow: 0 3px 14px alpha(@accent, .60); }
button.go:disabled { background: @plain; box-shadow: none; } button.go:disabled label, button.go:disabled image { color: @dim; }
button.plain { background: @plain; border-radius: 8px; padding: 9px 16px; } button.plain:hover { background: @plainhover; }
button.plain label { font-size: 14px; font-weight: 500; }
button.chip { background: @card; border: 1px solid @line; border-radius: 999px; padding: 6px 15px; } button.chip label { font-weight: 600; }
button.chip.on { background: linear-gradient(to bottom, shade(@accent, 1.18), @accent); border-color: @accent; box-shadow: 0 2px 8px alpha(@accent, .35); } button.chip.on label { color: white; }
entry { background: @field; background-image: none; color: @text; border: 1px solid @line; border-radius: 10px; padding: 9px 12px; min-height: 22px; font-size: 15px; box-shadow: none; caret-color: @accent; }
entry:focus { border: 2px solid @accent; padding: 8px 11px; }
.bar { background: @line; }
.percent { font-size: 24px; font-weight: 700; } .percent.large { font-size: 44px; } .percent.done { color: @green; } .percent.failed { color: @red; }
.value { font-size: 20px; font-weight: 700; }
progressbar trough { min-height: 14px; border-radius: 7px; background: @plain; border: none; }
progressbar progress { min-height: 14px; border-radius: 7px; background-image: linear-gradient(to right, @accent, @teal); border: none; }
progressbar.done progress { background-image: none; background: @green; } progressbar.failed progress { background-image: none; background: @red; }
.lock { background: radial-gradient(circle at 15% 10%, mix(@window, @accent, .30), transparent 55%), radial-gradient(circle at 85% 95%, mix(@window, @purple, .30), transparent 55%), linear-gradient(@window, @window); }
.dialog { background: @card; border: 1px solid @line; }
.dialog box { background: transparent; }
spinner { color: @accent; }
scrollbar { background: transparent; border: none; } scrollbar slider { background: alpha(@dim, .5); border-radius: 9px; min-width: 7px; }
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
        self.title_text = ""; self.link_state = (None, ""); self.ejected = None; self.badges = {}
        self.link = self.badge = None; self.ended = False; self.progress_visit = 0; self.place = None
        self.mode = "image"; self.search = 0; self.visit = 0; self.asking = False; self.saving = threading.Lock()
        self.crypt, self.folders, self.pick, self.unlock_row = {}, None, None, None       # encrypted areas per disk, folder choice
        self.seen, self.preparing = [], False; self.work(lambda: core.known_wifi(HERE), lambda *_: None)
        self.section = "start"; self.page = None; self.known = False; self.steps_seen = 0; self.wide = False
        core.set_keyboard(self.settings["keyboard"])
        self.screens = core.screens(); self.restore_screen()
        self.apply_look()
        access = core.Reporter.load(HERE)
        self.reporter = core.Reporter(access, lambda ok, text: GLib.idle_add(self.show_link, ok, text)) if access else None
        if self.reporter: self.show_link(None, "Verbindung wird aufgebaut …"); self.reporter.on_sent = self.sent; self.reporter.start(); self.work(self.watch_disks, lambda *_: None); core.Remote(self.reporter, lambda: core.overview(self.seen, self.health, self.job, self.crypt), lambda *order: GLib.idle_add(lambda: (self.order(*order), False)[1]), lambda on: GLib.idle_add(lambda: (self.remote_control(on), False)[1])).start()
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
        colors = "".join(f"@define-color {k} {v};\n" for k, v in COLORS[theme].items())
        self.provider.load_from_data((colors + re.sub(r"(\d+)px", lambda m: m[0] if m[1] in ("1", "2") else f"{self.px(int(m[1]))}px", CSS)).encode())
        s = Gtk.Settings.get_default(); s.set_property("gtk-application-prefer-dark-theme", theme == "dark"); s.set_property("gtk-icon-theme-name", "Adwaita")
        s.set_property("gtk-enable-animations", True)
    def screen_height(self):
        mode = self.screens[0]["current"] if self.screens else None
        return min(mode) if mode else 800
    def icon(self, name, size=17): i = Gtk.Image.new_from_icon_name(name + "-symbolic", Gtk.IconSize.BUTTON); i.set_pixel_size(self.px(size)); return i
    def tile(self, name, color="accent", size=38):
        box = Gtk.Box(); i = self.icon(name, size * 0.5); i.set_halign(Gtk.Align.CENTER); box.pack_start(i, True, True, 0)
        box.set_size_request(self.px(size), self.px(size)); box.set_valign(Gtk.Align.CENTER); mark(box, True, "tile"); mark(box, True, "tile-" + color); return box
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
    def drawing(self, width, height, inside):
        """Small picture from SVG in design pixels."""
        image = Gtk.Image()
        try: loader = GdkPixbuf.PixbufLoader(); loader.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.px(width)}" height="{self.px(height)}" viewBox="0 0 {width} {height}">{inside}</svg>'.encode()); loader.close(); image.set_from_pixbuf(loader.get_pixbuf())
        except GLib.Error: pass
        return image
    def screen_drawing(self, mode, on):
        """A display with the proportions of the resolution."""
        c = COLORS[self.settings["theme"]]; h = 24; w = min(44, h * mode[0] / mode[1]); x = 24 - w / 2; color = c["accent"] if on else c["dim"]
        return self.drawing(48, 36, f'<rect x="{x:.1f}" y="2" width="{w:.1f}" height="{h}" rx="3" fill="{color}" fill-opacity=".22" stroke="{color}" stroke-width="1.8"/><path d="M24 26v5M17 32.5h14" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/>')
    def theme_drawing(self, theme):
        c = COLORS[theme]; tiles = "".join(f'<rect x="{12 + i * 34}" y="22" width="28" height="18" rx="3" fill="{c["card"]}" stroke="{c["line"]}"/><circle cx="{18 + i * 34}" cy="28" r="2.4" fill="{x}"/>' for i, x in enumerate((c["accent"], c["orange"], c["purple"], c["green"])))
        return self.drawing(150, 72, f'<rect x=".5" y=".5" width="149" height="71" rx="8" fill="{c["window"]}" stroke="{c["line"]}"/><rect x="12" y="9" width="46" height="6" rx="3" fill="{c["text"]}" fill-opacity=".8"/>{tiles}<rect x="12" y="46" width="130" height="8" rx="3" fill="{c["card"]}" stroke="{c["line"]}"/><rect x="50" y="59" width="50" height="8" rx="4" fill="{c["dock"]}" stroke="{c["line"]}"/><circle cx="58" cy="63" r="2.2" fill="{c["accent"]}"/><circle cx="68" cy="63" r="2.2" fill="{c["accent"]}"/><circle cx="78" cy="63" r="2.2" fill="{c["accent"]}"/>')
    def work(self, action, done):
        """Slow work outside the window's thread; `done(result, error)` runs in the window."""
        def go():
            try: result, error = action(), None
            except Exception as e: traceback.print_exc(); result, error = None, str(e) or type(e).__name__
            GLib.idle_add(lambda: (done(result, error), False)[1])
        threading.Thread(target=go, daemon=True).start()
    def dialog(self, title, text, buttons, icon="dialog-warning", color="orange", seconds=0, power=False):
        """`buttons`: [(text, answer, style)]; the first one is also the answer for Esc and when the time is up."""
        if self.remote and not power: return buttons[0][1]
        d = Gtk.Dialog(transient_for=self, modal=True, title=title); d.set_decorated(False); d.set_resizable(False); d.set_position(Gtk.WindowPosition.CENTER_ON_PARENT); mark(d, True, "dialog")
        box = d.get_content_area(); box.set_border_width(self.px(24)); box.set_spacing(self.px(20))
        detail = label(text, "sub", wrap=True); detail.set_max_width_chars(46); head = self.titled(icon, color, label(title, "h2", wrap=True), detail, size=46)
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
    def ask(self, title, text, yes, power=False): return self.dialog(title, text, [("Abbrechen", False, "plain"), (yes, True, "go")], "dialog-information", "accent", power=power)

    # ---------------------------------------------------------------- frame: title bar, page, dock – like the window of OS Studio
    def frame(self, dock=True, width=1500, bar=True):
        """Builds the window's skeleton; returns the empty, scrolling page."""
        self.visit += 1; self.badge = None
        for old in self.room.get_children(): old.destroy()
        area = column(0); self.room.pack_start(area, True, True, 0)
        if bar:
            top = Gtk.Box(); mark(top, True, "topbar"); top.set_center_widget(label("OSStudio Revive")); area.pack_start(top, False, False, 0)
        scroll = self.scroll = Gtk.ScrolledWindow(); scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        room = Gtk.Box(); mark(room, True, "page"); place = (self.section, dock); mark(room, place != self.place, "fresh"); self.place = place; self.page = column(self.px(18)); self.page.set_border_width(self.px(28))
        full = self.get_allocated_width() if self.get_allocated_width() > 100 else Gdk.Screen.get_default().get_width()
        target = min(self.px(width), full); self.wide = target >= self.px(720); self.columns3 = target >= self.px(900)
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
        full = self.get_allocated_width() if self.get_allocated_width() > 100 else Gdk.Screen.get_default().get_width()
        height = self.get_allocated_height() if self.get_allocated_height() > 100 else self.screen_height()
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
        right = column(0); box.pack_start(right, True, True, 0); scroll = Gtk.ScrolledWindow(); scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC); inside = Gtk.Box(); mark(inside, True, "page"); mark(inside, self.place != ("assistant", at), "fresh"); self.place = ("assistant", at)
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
        if self.badge: self.badge.set_visible(bool(self.badge.get_text()))
    def dock(self):
        """The floating bar at the bottom of OS Studio: icons in groups, the open page is blue with a small dot."""
        line = row(self.px(6)); mark(line, True, "dock"); self.badge = None
        def item(icon, text, action, key=None):
            on = key == self.section; box = column(self.px(2)); b = self.button("", action, "dockitem", self.icon(icon, 22)); mark(b, on); b.set_can_focus(False)
            bubble = Gtk.Popover(); bubble.set_relative_to(b); bubble.set_position(Gtk.PositionType.TOP); bubble.set_modal(False); mark(bubble, True, "bubble"); name = label(text); name.show(); bubble.add(name)
            b.connect("enter-notify-event", lambda *_: bubble.popup()); b.connect("leave-notify-event", lambda *_: bubble.popdown()); b.connect("destroy", lambda *_: bubble.destroy())
            top = Gtk.Overlay(); top.add(b)
            if key == "rescue":
                self.badge = label("", "dockbadge"); self.badge.set_halign(Gtk.Align.END); self.badge.set_valign(Gtk.Align.START); top.add_overlay(self.badge); top.set_overlay_pass_through(self.badge, True)
            point = Gtk.Box(); point.set_size_request(self.px(4), self.px(4)); point.set_halign(Gtk.Align.CENTER); mark(point, True, "point"); mark(point, not on, "off")
            box.pack_start(top, False, False, 0); box.pack_start(point, False, False, 0); line.pack_start(box, False, False, 0)
        def gap(): w = Gtk.Box(); w.set_size_request(1, self.px(26)); w.set_valign(Gtk.Align.CENTER); w.set_margin_start(self.px(6)); w.set_margin_end(self.px(6)); mark(w, True, "dockline"); line.pack_start(w, False, False, 0)
        item("go-home", "Übersicht", lambda: self.go("home"), "home"); gap()
        item("drive-harddisk", "Festplatte retten", lambda: self.go("rescue"), "rescue"); item("network-wireless", "Internet", lambda: self.go("wifi"), "wifi"); gap()
        item("preferences-system", "Einstellungen", lambda: self.go("settings"), "settings"); item("system-reboot", "Neu starten", lambda: self.power_off(restart=True)); item("system-shutdown", "Ausschalten", self.power_off)
        bottom = Gtk.Box(); bottom.set_center_widget(line); bottom.set_margin_top(self.px(8)); bottom.set_margin_bottom(self.px(14))
        note = label("Licensed by kislab", "licence"); note.set_valign(Gtk.Align.END); note.set_margin_end(self.px(12)); bottom.pack_end(note, False, False, 0)
        self.show_badge(); return bottom
    def show_badge(self):
        """Progress on the dock icon, visible from every page."""
        w = self.badge
        if not w or not w.get_parent(): return
        w.set_text(f"{int(self.job.report.get('progress', 0) * 100)} %" if self.job and self.job.active else ""); w.set_visible(bool(w.get_text()))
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
            c = COLORS[self.settings["theme"]]; share = min(1, max(0, share)); r = 50 - 4.5; length = 2 * 3.14159265 * r; color, end = (c["green"], "#9df0b0") if state == "done" else (c["red"], c["orange"]) if state == "failed" else (c["accent"], c["teal"])
            arc = f'<circle cx="50" cy="50" r="{r}" fill="none" stroke="url(#run)" stroke-width="8" stroke-linecap="round" stroke-dasharray="{length * share:.2f} 400" transform="rotate(-90 50 50)"/>' if share > 0.002 else ""
            svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{n}" height="{n}" viewBox="0 0 100 100"><defs><linearGradient id="run" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{color}"/><stop offset="1" stop-color="{end}"/></linearGradient></defs><circle cx="50" cy="50" r="{r}" fill="none" stroke="{c["plain"]}" stroke-width="8"/>{arc}</svg>'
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
        p = self.frame(dock=False, bar=False); p.set_valign(Gtk.Align.CENTER); p.set_spacing(0); self.place = None; mark(p, False, "fresh"); visit = self.visit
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
        return False
    def show_link(self, ok, text):
        self.link_state = (ok, text)
        w = self.link
        if not w or not w.get_parent() or self.section != "home": return
        w.set_text(text); [mark(w, False, x) for x in ("good", "warning", "unknown")]; mark(w, True, "unknown" if ok is None else "good" if ok else "warning")

    def go(self, section):
        self.section = section
        if section == "home": self.home()
        elif section == "wifi": self.wifi_page()
        elif section == "settings": self.settings_page()
        elif section == "saved": self.saved_page()
        elif self.job: self.show_progress()
        elif self.disks: self.show_rescue()
        else: self.find_disks()

    # ---------------------------------------------------------------- overview
    def home(self):
        self.frame(); hour = time.localtime().tm_hour
        top = row(self.px(16)); top.pack_start(self.picture(54), False, False, 0)
        top.pack_start(self.header("Guten Morgen" if 5 <= hour < 11 else "Hallo" if 11 <= hour < 18 else "Guten Abend", "Alles auf einen Blick – Rechner, Festplatten, Internet und laufende Rettung."), True, True, 0)
        clock, day = label("", "clock", xalign=1.0), label("", "dim", xalign=1.0); times = column(0); times.set_valign(Gtk.Align.CENTER); times.pack_start(clock, False, False, 0); times.pack_start(day, False, False, 0); top.pack_end(times, False, False, 0); self.add_all(top)
        def tile(icon, color, caption, title, detail, action, badge=None):
            box = column(self.px(8)); top = row(self.px(8)); top.pack_start(self.tile(icon, color, 30), False, False, 0); top.pack_start(label(caption, "sub"), False, False, 0)
            if badge: b = label(badge[0], "badge", badge[1]); b.set_valign(Gtk.Align.CENTER); top.pack_end(b, False, False, 0)
            title = title if isinstance(title, Gtk.Widget) else label(title, "h2", wrap=True, chars=22); detail = detail if isinstance(detail, Gtk.Widget) else label(detail, "dim", wrap=True, chars=26)
            title.set_margin_top(self.px(4)); [box.pack_start(w, False, False, 0) for w in (top, title, detail)]; box.set_size_request(-1, self.px(104)); return self.button("", action, "card", box)
        job = self.job; running = job and job.active; net, netdetail = label("Wird geprüft …", "h2", wrap=True, chars=22), label("", "dim", wrap=True, chars=26); disks, diskdetail = label("Wird gesucht …", "h2", wrap=True, chars=22), label("", "dim", wrap=True, chars=26)
        rescue = lambda: self.go("rescue")
        self.add_all(self.grid([tile("computer", "accent", "Dieser Rechner", core.machine() or "Unbekannt", "Gestartet vom Rettungs-Stick", lambda: self.go("settings")),
                                tile("drive-harddisk", "orange", "Festplatten", disks, diskdetail, rescue), tile("network-wireless", "teal", "Internet", net, netdetail, lambda: self.go("wifi")),
                                tile("media-playback-start", "purple", "Vorgang", f"Rettung läuft · {int(job.report.get('progress', 0) * 100)} %" if running else "Nichts läuft", job.report.get("title", "") if running else "Bereit für die nächste Festplatte", rescue, ("Läuft", "good") if running else None)], 4 if self.columns3 else 2))
        self.add_all(label("Schnellaktionen", "h2"))
        def action(icon, color, title, detail, go): return self.button("", go, "card", self.titled(icon, color, title, detail, self.icon("go-next", 13), chars=28))
        self.add_all(self.grid([action("drive-harddisk", "orange", "Festplatte retten", "Festplatte wählen, Ziel wählen, fertig", rescue), action("network-wireless", "teal", "Internet verbinden", "WLAN auswählen oder Kabel prüfen", lambda: self.go("wifi")),
                                action("video-display", "accent", "Bildschirm anpassen", "Auflösung, Schriftgröße, hell oder dunkel", lambda: self.go("settings")), action("input-keyboard", "purple", "Tastatur ändern", "Deutsch, Apple, Schweiz und weitere", lambda: self.go("settings")),
                                action("user-trash", "green", "Frühere Rettungen löschen", "Platz auf der Zielfestplatte schaffen", lambda: self.go("saved")), action("system-reboot", "red", "Neu starten", "Vorher wird alles gesichert", lambda: self.power_off(restart=True))], 3 if self.columns3 else 2))
        self.link = label("", "badge"); self.add_all(self.card(self.titled("network-server", "green", "Werkstatt-Datenbank", "Rettungen erscheinen in OS Studio unter Werkstatt → Datenrettung.", self.link, chars=90))); self.show_link(*self.link_state); self.shown()
        visit = self.visit
        def tick():
            if visit != self.visit: return False
            t = time.localtime(); clock.set_text(time.strftime("%H:%M", t)); day.set_text(f"{DAYS[t.tm_wday]}, {t.tm_mday}. {MONTHS[t.tm_mon - 1]}"); return True
        tick(); GLib.timeout_add(5000, tick)
        def found(result, error):
            if visit != self.visit: return
            if result is not None and not running: self.disks = result; self.keep_choice()
            n = len(self.disks); disks.set_text("Keine gefunden" if not n else "1 Festplatte" if n == 1 else f"{n} Festplatten"); diskdetail.set_text(", ".join(d.name for d in self.disks[:3]) or "Bitte anschließen")
        def checked(name, _):
            if visit != self.visit: return
            net.set_text(name or "Nicht verbunden"); netdetail.set_text("Verbunden" if name else "WLAN auswählen oder Kabel anschließen")
        if running: found(None, None)
        else: self.work(core.disks, found)
        self.work(core.online, checked)

    # ---------------------------------------------------------------- earlier rescues on the target drives
    def busy(self): return bool(self.job and self.job.active) or self.preparing or bool(self.job) and self.ejected == "busy"
    def saved_page(self):
        self.frame(); visit = self.visit; self.add_all(self.header("Frühere Rettungen", "Gerettete Daten auf den angeschlossenen Zielfestplatten. Was du hier löschst, ist endgültig weg."))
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
                end = row(self.px(12)); badge = label(state[0], "badge", state[1]); badge.set_valign(Gtk.Align.CENTER); end.pack_start(badge, False, False, 0); end.pack_start(self.button("Löschen …", lambda x=x: self.delete_saved([x])), False, False, 0)
                area.pack_start(self.card(self.titled("drive-harddisk", "orange", x["title"] or x["disk"], f"{x['disk']} · {core.size(x['bytes'])} · {t.tm_mday}. {MONTHS[t.tm_mon - 1]} {t.tm_year} · auf „{x['target']}“", end, chars=80)), False, False, 0)
            if items and len(items) > 1: self.foot.pack_end(self.button(f"Alle {len(items)} löschen …", lambda: self.delete_saved(items)), False, False, 0); self.foot.show_all()
            area.show_all()
        self.work(lambda: core.earlier(core.disks()), found)
    def delete_saved(self, items):
        if self.busy(): return
        what = f"„{items[0]['title'] or items[0]['disk']}“" if len(items) == 1 else f"{len(items)} Rettungen"
        if not self.dialog(f"{what} endgültig löschen?", f"{core.size(sum(x['bytes'] for x in items))} gerettete Daten werden gelöscht. Das lässt sich nicht rückgängig machen.", [("Abbrechen", False, "plain"), ("Löschen", True, "go")], "user-trash", "red"): return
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
            self.stage_title("input-keyboard", "purple", "Welche Tastatur ist angeschlossen?", "Damit Auftragsnummern und WLAN-Passwörter richtig ankommen.")
            cards = self.keyboards(2); self.part("Tastatur", cards); self.part("Ausprobieren", self.test_field)
        elif at == 2:
            self.stage_title("network-wireless", "teal", "Mit dem Internet verbinden", "Dann erscheint jede Rettung automatisch in OS Studio. Ohne Internet geht es auch, sie wird später übertragen."); self.wifi_cards()
        else:
            self.stage_title("object-select", "green", "Alles bereit", "Diese Einstellungen kannst du jederzeit unten im Dock unter „Einstellungen“ ändern.")
            mode = self.screens[0]["current"] if self.screens else None; kb = core.KEYBOARDS[self.settings["keyboard"]]; net = label("Wird geprüft …", "dim", wrap=True, chars=26); cards = []
            for icon, color, name, text in (("video-display", "accent", "Bildschirm", f"{mode[0]} × {mode[1]}" if mode else "Automatisch"), ("input-keyboard", "purple", "Tastatur", f"{kb[2]} · {kb[3]}"),
                                            ("network-wireless", "teal", "Internet", net), ("network-server", "green", "Werkstatt-Datenbank", self.link_state[1])):
                cards.append(self.card(self.titled(icon, color, name, text, size=44, chars=24)))
            visit = self.visit; self.work(core.online, lambda name, _: visit == self.visit and net.set_text(name or "Nicht verbunden"))
            self.add_all(self.grid(cards, 2 if self.wide else 1)); self.part("So geht es weiter", self.card(self.titled("drive-harddisk", "orange", "1. Kaputte Festplatte anschließen", "Von ihr wird nur gelesen."), self.titled("drive-harddisk-usb", "accent", "2. Leere Festplatte im Format ExFAT anschließen", "Darauf landen die geretteten Daten."), self.titled("media-playback-start", "green", "3. „Festplatte retten“ öffnen und starten", "Alles Weitere läuft von selbst."), spacing=14))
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
        size = self.card(self.titled("preferences-desktop-font", "purple", "Größe von Schrift und Knöpfen"), self.size_chips()); look = self.card(self.titled("display-brightness", "orange", "Aussehen"), self.theme_cards())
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
                GLib.timeout_add(700, lambda: (self.again(), then(error), False)[2])       # the window has its new size by then
            self.work(lambda: core.set_mode(screen["name"], m), done)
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
        cards = self.keyboards(4 if self.wide else 2); self.add_all(self.card(self.titled("input-keyboard", "purple", "Tastatur"), cards, self.test_field))
    def settings_page(self):
        self.frame(); self.add_all(self.header("Einstellungen", "Werden auf dem Stick gespeichert. Die Auflösung merkt er sich für jedes Computermodell.")); self.display_cards(both=True); self.keyboard_cards()
        self.add_all(self.card(self.titled("preferences-system", "teal", "Einrichtung", "Alle Schritte noch einmal durchgehen.", self.button("Einrichtung starten", lambda: self.assistant(0))))); self.shown()

    # ---------------------------------------------------------------- internet
    def wifi_page(self):
        self.frame(); self.add_all(self.header("Internet", "Damit Rettungen automatisch in OS Studio erscheinen.")); self.wifi_cards(); self.shown()
    def wifi_cards(self):
        visit = self.visit; state = self.titled("network-server", "teal", "Verbindung wird geprüft …"); status = self.card(state); area = column(self.px(10)); self.add_all(status, area)
        area.pack_start(self.titled("network-wireless", "accent", "WLAN wird gesucht …"), False, False, 0)
        def checked(name, _):
            if visit != self.visit: return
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
        d = Gtk.Dialog(transient_for=self, modal=True, title=title); d.set_decorated(False); d.set_position(Gtk.WindowPosition.CENTER_ON_PARENT); mark(d, True, "dialog")
        box = d.get_content_area(); box.set_border_width(self.px(24)); box.set_spacing(self.px(16)); info = label(text, "sub", wrap=True); info.set_max_width_chars(40)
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
    def step_card(self, number, title, active, hero=None, end=None):
        box = column(self.px(12)); mark(box, True, "card"); mark(box, active, "active"); top = Gtk.Box(); pill = label(f"{number} · {title}", "pill"); mark(pill, active, "active"); top.pack_start(pill, False, False, 0)
        if end: top.pack_end(end, False, False, 0)
        top.set_size_request(-1, self.px(32)); pill.set_valign(Gtk.Align.CENTER); box.pack_start(top, False, False, 0)
        if hero: area = Gtk.Box(); area.set_size_request(-1, self.px(84)); mark(area, True, hero[0]); area.pack_start(self.icon(hero[1], 40), True, True, 0); box.pack_start(area, False, False, 0)
        return box
    def item(self, title, detail, action, on, badge=None, extra=None):
        text = column(self.px(3)); top = row(self.px(8)); name = label(title, "name", wrap=True, chars=20); top.pack_start(name, True, True, 0)
        if badge: badge.set_valign(Gtk.Align.START); top.pack_end(badge, False, False, 0)
        text.pack_start(top, False, False, 0); text.pack_start(label(detail, "dim", wrap=True, chars=30), False, False, 0)
        if extra: text.pack_start(extra, False, False, 0)
        b = self.button("", action, "item", text); mark(b, on); return b
    def show_rescue(self, error=None):
        self.section = "rescue"; self.frame(); d = self.source; usable, hints = core.targets(self.disks, d) if d else ([], [])
        if self.target not in usable:
            old = [t for t in usable if self.target and t.path == self.target.path]; self.target = old[0] if old else usable[0] if len(usable) == 1 else None
        files = bool(d and d.readable_parts)
        if self.mode != "image" and not files: self.mode = "image"
        self.add_all(self.header("Festplatte retten", "Festplatte wählen, Ziel wählen, fertig."))
        if error: self.add_all(self.note(error))
        # 1 – the faulty disk
        again = self.button("", self.find_disks, "icon", self.icon("view-refresh", 16)); again.set_tooltip_text("Neu suchen"); one = self.step_card(1, "Festplatte", not d, ("hero1", "drive-harddisk"), again); self.badges = {}
        if not self.disks: one.pack_start(label("Keine Festplatte gefunden. Bitte anschließen und neu suchen. Macs mit Apple-Chip werden nicht unterstützt.", "warntext", wrap=True, chars=30), False, False, 0)
        for x in self.disks:
            badge = label("Prüfung …", "badge", "unknown"); detail = label("", "dim", wrap=True, chars=30); names = ", ".join(y.label for y in x.parts if y.label and y.label != "EFI")
            facts = " · ".join(y for y in (core.size(x.bytes), "USB" if x.usb else "eingebaut", x.kind and x.kind + "-Festplatte", x.formats, names) if y)
            one.pack_start(self.item(x.name, facts, lambda x=x: self.choose_source(x), x is d, badge, detail), False, False, 0); self.badges[x.path] = (badge, detail)
        one.pack_start(label("Von dieser Festplatte wird nur gelesen. Es wird nichts gelöscht oder verändert.", "dim", wrap=True, chars=30), False, False, 0)
        # 2 – target and kind
        two = self.step_card(2, "Ziel", bool(d) and not self.target, ("hero2", "drive-harddisk-usb"))
        if not d: two.pack_start(label("Wähle zuerst die Festplatte, die gerettet werden soll.", "dim", wrap=True, chars=30), False, False, 0)
        for t in usable: two.pack_start(self.item(t.label or t.disk.name, f"{t.disk.name} · {core.size(t.bytes)} · {core.WRITABLE[t.fstype]}", lambda t=t: self.pick_target(t), t is self.target), False, False, 0)
        if d and not usable: two.pack_start(label("Bitte eine Zielfestplatte im Format ExFAT anschließen, die größer ist als die kaputte, und neu suchen. Andere Formate gehen als Ziel nicht.", "warntext", wrap=True, chars=30), False, False, 0)
        for h in hints: two.pack_start(label(h, "dim", wrap=True, chars=30), False, False, 0)
        if d:
            two.pack_start(label("Was soll gerettet werden?", "name"), False, False, 0)
            for mode, name, text in (("image", "Ganze Festplatte", "Empfohlen, auch bei Defekten. Das Abbild öffnest du am Mac."), ("files", "Nur Dateien", "Schneller, für lesbare Festplatten. Klappt es nicht, folgt die ganze Festplatte." if files else "Hier nicht möglich (verschlüsselt oder beschädigt)."),
                                     ("pick", "Nur bestimmte Ordner", self.pick_text() or "Zum Beispiel nur Bilder und Dokumente. Schont die Festplatte.")):
                if mode == "pick" and not files: continue
                b = self.item(name, text, lambda m=mode: self.pick_mode(m), self.mode == mode); b.set_sensitive(mode == "image" or files); two.pack_start(b, False, False, 0)
            self.unlock_row = column(self.px(8)); two.pack_start(self.unlock_row, False, False, 0)
        # 3 – name and start
        ready = bool(d and self.target and (self.mode != "pick" or self.pick)); three = self.step_card(3, "Retten", ready); ring, _ = self.ring(116); three.pack_start(ring, False, False, 0)
        three.pack_start(label("Auftragsnummer oder Name", "name"), False, False, 0)
        self.entry = Gtk.Entry(); self.entry.set_max_length(60); self.entry.set_width_chars(8); self.entry.set_text(self.title_text); self.entry.set_placeholder_text("z. B. 4711"); self.entry.connect("changed", lambda e: setattr(self, "title_text", e.get_text()))
        self.entry.connect("activate", lambda *_: self.go_button.get_sensitive() and self.start()); three.pack_start(self.entry, False, False, 0)
        self.go_button = self.button("Rettung starten", self.start, "go", icon="media-playback-start"); self.go_button.set_sensitive(ready); three.pack_start(self.go_button, False, False, 0)
        three.pack_start(label("Unter diesem Namen findest du die Rettung in OS Studio. Du kannst jederzeit anhalten und später weitermachen.", "dim", wrap=True, chars=30), False, False, 0)
        if self.columns3:
            line = row(self.px(8)); group = Gtk.SizeGroup(mode=Gtk.SizeGroupMode.HORIZONTAL)
            for i, c in enumerate((one, two, three)):
                if i: arrow = self.icon("go-next", 14); mark(arrow, True, "chevron"); line.pack_start(arrow, False, False, 0)
                group.add_widget(c); line.pack_start(c, True, True, 0)
            self.page.pack_start(line, True, True, 0)
        else: self.add_all(one, two, three)
        hint = self.icon("dialog-information", 16); box = row(self.px(12)); mark(box, True, "card"); box.pack_start(hint, False, False, 0)
        box.pack_start(label("Danach: Zielfestplatte an den Mac anschließen und in OS Studio unter Werkstatt → Datenrettung „Daten öffnen“ wählen.", "dim", wrap=True, chars=120), True, True, 0); self.add_all(box)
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
        if not title: self.message("Auftragsnummer fehlt", "Bitte eine Auftragsnummer oder einen Namen eingeben, damit du die Rettung in OS Studio wiederfindest."); self.entry.grab_focus(); return
        def failed(text): self.show_rescue(); self.message("Zielfestplatte nicht nutzbar", text)
        def again(percent): return self.dialog("Angefangene Rettung gefunden", f"Auf der Zielfestplatte liegt eine angefangene Rettung dieser Festplatte ({percent} %). Dort weitermachen?", [("Neu beginnen", False, "plain"), ("Weitermachen", True, "go")], "media-playback-start", "accent")
        self.begin(self.source, self.target, "files" if self.mode == "pick" else self.mode, title, again, failed, lambda: None, self.pick if self.mode == "pick" else None)
    def begin(self, d, part, mode, title, again, failed, started, pick=None):
        """Prepares the target disk and starts; the same for orders on this screen and from OS Studio."""
        target = core.Target(part); self.preparing = True
        self.waiting("Zielfestplatte wird vorbereitet …", dock=False)          # no way to start a second one meanwhile
        def prepare():
            self.close_folders(); target.mount()
            for _, r in core.saved_reports(target.root):         # reports from a rescue without internet
                if self.reporter and not r.get("synced"): self.reporter.push(r, urgent=True)
            return core.resumable(target.root, d) if mode == "image" else None
        def ready(found, error):
            if error: self.preparing = False; failed(error); return
            resume = found if found and again(int(found[1].get("progress", 0) * 100)) else None
            self.ejected = None; self.job = core.Job(d, target, mode, title, self.changed, self.health.get(d.path, ("unknown", "")), resume, pick); self.preparing = False
            self.go("rescue"); self.job.start(); started()
        self.work(prepare, ready)

    # ---------------------------------------------------------------- orders from OS Studio, for computers without a working screen or keyboard
    def watch_disks(self):
        """Keeps the list for OS Studio fresh. Not during a rescue, so nothing disturbs the failing disk."""
        while True:
            if not (self.job and self.job.active):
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
            job = self.job; active = bool(job and job.active); ring.set_visible(bool(job)); wheel.set_visible(not job)
            if job:
                r = dict(job.report); set_ring(r.get("progress", 0), "" if active else r["state"]); wait.set_text("Bitte warten" if active else {"done": "Rettung fertig", "paused": "Rettung angehalten"}.get(r["state"], "Rettung nicht abgeschlossen"))
                step.set_text(job.step if active else " ".join(x for x in (r.get("message", ""), {"yes": "Die Zielfestplatte kann jetzt abgezogen werden.", "no": "Die Zielfestplatte erst nach dem Herunterfahren abziehen."}.get(self.ejected, "")) if x))
            else: step.set_text("Zielfestplatte wird vorbereitet …" if self.preparing else "Gleich geht es weiter.")
            return True
        refresh(); GLib.timeout_add(1000, refresh)

    # ---------------------------------------------------------------- 3 – progress
    def show_progress(self):
        r = self.job.report; self.section = "rescue"; self.frame(); self.progress_visit = self.visit; self.ended = False
        self.head = label("Rettung läuft", "h1"); head = column(self.px(6)); head.pack_start(self.head, False, False, 0)
        head.pack_start(label(f"{r.get('title')} · {self.job.disk.name} → {self.job.target.name}", "sub", wrap=True), False, False, 0)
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
                                   self.titled("drive-harddisk-usb", "green", self.job.target.name, "Ganze Festplatte als Abbild" if self.job.mode == "image" else "Nur ausgewählte Ordner" if self.job.pick else "Nur Dateien", chars=30), spacing=14), True, True, 0)
        self.add_all(head); both = self.grid([left, right], 2 if self.columns3 else 1); self.page.pack_start(both, False, False, 0)
        self.pause = self.button("Anhalten", self.stop, icon="media-playback-pause"); self.foot.pack_start(self.pause, False, False, 0)
        self.other = self.button("Nächsten Weg versuchen", self.skip, icon="media-skip-forward"); self.foot.pack_start(self.other, False, False, 0)
        self.shown(); self.update()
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
        if not job: return
        # One snapshot: the job thread may finish while this runs.
        r = dict(job.report); active = r["state"] == "running"; share = r.get("progress", 0)
        if not active and self.ejected is None: self.eject(job)
        self.show_badge()
        if self.section != "rescue" or self.progress_visit != self.visit or self.ended: return
        self.set_ring(share, "" if active else r["state"])
        self.step.set_text(job.step if active else r.get("message", ""))
        self.way.set_text(f"Weg {job.way} von {len(core.WAYS)}" if active and job.mode == "image" and job.way else "Festplatte retten"); self.other.set_visible(active and job.mode == "image" and job.way > 1)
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

    # ---------------------------------------------------------------- power
    def power_off(self, restart=False):
        verb = "neu starten" if restart else "ausschalten"; running = self.job is not None and self.job.active
        if not self.ask(f"Rechner {verb}?", "Es läuft noch eine Rettung. Sie wird angehalten und kann später fortgesetzt werden." if running else "Vorher wird alles gesichert.", verb[0].upper() + verb[1:], power=True): return
        self.end(restart)
    def end(self, restart):
        job = self.job
        def end():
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
