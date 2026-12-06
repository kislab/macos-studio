"""OS Studio – Kurzanleitung (A4, Deutsch) with reportlab. Usage: make_guide.py <shots-dir> <out.pdf> <version>"""
import sys
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import cm
from reportlab.lib import colors
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (BaseDocTemplate, PageTemplate, Frame, Paragraph, Spacer, Image, Table, TableStyle,
                                KeepTogether, PageBreak)

shots, out, version = sys.argv[1], sys.argv[2], sys.argv[3]
FONTS = "/System/Library/Fonts/Supplemental/"
pdfmetrics.registerFont(TTFont("Arial", FONTS + "Arial.ttf"))
pdfmetrics.registerFont(TTFont("Arial-Bold", FONTS + "Arial Bold.ttf"))
pdfmetrics.registerFontFamily("Arial", normal="Arial", bold="Arial-Bold", italic="Arial", boldItalic="Arial-Bold")

BLUE = colors.HexColor("#2563EB")
GRAY = colors.HexColor("#6B7280")
LIGHT = colors.HexColor("#EEF2FF")
WARN = colors.HexColor("#FFF7ED")
WARN_LINE = colors.HexColor("#F97316")

body = ParagraphStyle("body", fontName="Arial", fontSize=10, leading=14.5, textColor=colors.HexColor("#111827"))
small = ParagraphStyle("small", parent=body, fontSize=8.5, leading=12, textColor=GRAY)
h1 = ParagraphStyle("h1", parent=body, fontName="Arial-Bold", fontSize=26, leading=30, spaceAfter=4)
h2 = ParagraphStyle("h2", parent=body, fontName="Arial-Bold", fontSize=15, leading=19, spaceBefore=14, spaceAfter=6, textColor=BLUE)
h3 = ParagraphStyle("h3", parent=body, fontName="Arial-Bold", fontSize=11, leading=15, spaceBefore=6, spaceAfter=3)
lead = ParagraphStyle("lead", parent=body, fontSize=11.5, leading=16, textColor=GRAY)
cell = ParagraphStyle("cell", parent=body, fontSize=9.5, leading=13)


def P(text, style=body):
    return Paragraph(text, style)


def steps(items):
    """Numbered steps in a blue circle-like column."""
    rows = [[P(f"<b>{i}</b>", ParagraphStyle("n", parent=body, textColor=colors.white, alignment=1)), P(t, cell)]
            for i, t in enumerate(items, 1)]
    table = Table(rows, colWidths=[0.7 * cm, 15.3 * cm])
    style = [("VALIGN", (0, 0), (-1, -1), "TOP"), ("TOPPADDING", (0, 0), (-1, -1), 3), ("BOTTOMPADDING", (0, 0), (-1, -1), 3),
             ("LEFTPADDING", (1, 0), (1, -1), 8)]
    for r in range(len(rows)):
        style.append(("BACKGROUND", (0, r), (0, r), BLUE))
    table.setStyle(TableStyle(style))
    return table


def box(text, warn=False):
    t = Table([[P(text, cell)]], colWidths=[16 * cm])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), WARN if warn else LIGHT),
                           ("LINEBEFORE", (0, 0), (0, -1), 3, WARN_LINE if warn else BLUE),
                           ("LEFTPADDING", (0, 0), (-1, -1), 10), ("RIGHTPADDING", (0, 0), (-1, -1), 10),
                           ("TOPPADDING", (0, 0), (-1, -1), 7), ("BOTTOMPADDING", (0, 0), (-1, -1), 7)]))
    return t


def shot(name, caption, width=12.5 * cm):
    # Same height on the page whatever the window size; the width follows the picture.
    from reportlab.lib.utils import ImageReader
    w, h = ImageReader(f"{shots}/{name}.jpg").getSize()
    height = width * 836 / 1456
    img = Image(f"{shots}/{name}.jpg", width=height * w / h, height=height)
    return KeepTogether([Spacer(1, 4), img, P(caption, ParagraphStyle("cap", parent=small, alignment=1)), Spacer(1, 6)])


def on_page(canvas, doc):
    canvas.saveState()
    canvas.setFont("Arial", 8)
    canvas.setFillColor(GRAY)
    canvas.drawString(2.5 * cm, 1.3 * cm, f"OS Studio {version} · Kurzanleitung")
    canvas.drawRightString(A4[0] - 2.5 * cm, 1.3 * cm, f"Seite {doc.page}")
    canvas.setStrokeColor(colors.HexColor("#E5E7EB"))
    canvas.line(2.5 * cm, 1.7 * cm, A4[0] - 2.5 * cm, 1.7 * cm)
    canvas.restoreState()


doc = BaseDocTemplate(out, pagesize=A4, leftMargin=2.5 * cm, rightMargin=2.5 * cm, topMargin=2 * cm, bottomMargin=2.3 * cm,
                      title="OS Studio – Kurzanleitung", author="kislab", subject="Kurzanleitung für die Werkstatt")
frame = Frame(doc.leftMargin, doc.bottomMargin, doc.width, doc.height, id="f")
doc.addPageTemplates([PageTemplate(id="p", frames=[frame], onPage=on_page)])

s = []
s += [P("OS Studio", h1), P("Kurzanleitung für die Werkstatt", lead), Spacer(1, 10),
      P("OS Studio lädt macOS-Installer und iPhone-/iPad-Firmware direkt von Apple, erstellt bootfähige USB-Sticks, "
        "flasht und repariert iPhones und iPads, prüft den Zustand von Macs und erstellt Berichte für Kunden. "
        "Alles läuft lokal auf dem Mac – heruntergeladen wird nur von Apple.")]

s += [P("1. Installieren und erster Start", h2),
      steps(["DMG von der OS-Studio-Seite laden und öffnen, <b>OS Studio</b> auf <b>Programme</b> ziehen.",
             "OS Studio öffnen. Meldet macOS, dass die App nicht geprüft werden kann: <b>Systemeinstellungen › Datenschutz &amp; Sicherheit</b> öffnen, "
             "nach unten scrollen und bei OS Studio <b>„Dennoch öffnen“</b> klicken.",
             "Updates kommen danach automatisch: Gibt es eine neue Version, lädt OS Studio sie schon im Startbildschirm, installiert sie und startet neu."]),
      Spacer(1, 6),
      box("Die App ist nicht von Apple notarisiert. Die Warnung beim ersten Start ist deshalb normal und erscheint nur einmal."),
      shot("home", "Übersicht: dieser Mac, angeschlossene Geräte, USB-Sticks und laufende Vorgänge auf einen Blick")]

s += [P("2. macOS-USB-Stick erstellen", h2),
      steps(["<b>Installer laden</b>: gewünschte macOS-Version wählen und <b>Laden</b> drücken. Bricht die Verbindung kurz ab, lädt OS Studio von selbst weiter.",
             "<b>USB erstellen</b>: links den Installer wählen, in der Mitte den USB-Stick (mindestens 16 GB, besser 32 GB).",
             "<b>Stick erstellen</b> drücken. Im Terminal-Fenster das Mac-Passwort eingeben. Dauert etwa 15 Minuten.",
             "Vom Stick starten: <b>Apple Silicon</b> – Ein/Aus-Taste beim Einschalten gedrückt halten. "
             "<b>Intel</b> – Wahltaste (alt) beim Einschalten gedrückt halten."]),
      Spacer(1, 6),
      box("<b>Achtung:</b> Der USB-Stick wird vollständig gelöscht. Interne Laufwerke bietet OS Studio gar nicht erst an.", warn=True),
      Spacer(1, 4),
      P("Für einen anderen Mac: <b>Mac suchen</b> – Seriennummer, Modellnummer (z. B. A2337) oder Namen eingeben. "
        "OS Studio zeigt, welche macOS-Versionen dieser Mac unterstützt, und bietet den passenden Installer an.", body),
      shot("usb", "USB erstellen: 1 Installer · 2 Stick · 3 Erstellen")]

s += [P("3. iPhone und iPad", h2),
      P("Reparieren", h3),
      P("Hängt ein Gerät oder startet es nicht mehr, zuerst <b>Gerät › Reparieren</b> versuchen. Das System wird neu installiert, "
        "<b>Fotos, Apps und Daten bleiben erhalten</b>. Das Gerät muss dafür im Wiederherstellungs- oder DFU-Modus sein (siehe Abschnitt 4)."),
      P("Neu flashen (löscht alles)", h3),
      steps(["iPhone/iPad per Kabel anschließen – am besten <b>direkt am Mac</b>, nicht über einen Hub.",
             "Wenn möglich entsperren und <b>„Vertrauen“</b> tippen. Dann zeigt OS Studio Akku, Speicher, Seriennummer und ob <b>„Wo ist?“</b> an ist.",
             "Auf <b>Gerät</b> erst <b>Firmware laden</b>. Die Datei kommt von Apple und wird mit Apples Prüfsumme geprüft. "
             "Das Etikett <b>Signiert</b> zeigt, dass Apple diese Version noch zulässt.",
             "Gerät in den DFU- oder Wiederherstellungsmodus bringen und <b>Löschen und flashen …</b> drücken, dann bestätigen."]),
      Spacer(1, 6),
      box("<b>„Wo ist?“-Warnung:</b> Ist „Wo ist?“ noch an, warnt OS Studio vor dem Löschen: Das Gerät fragt danach nach der "
          "Apple-ID und dem Passwort des Besitzers (Aktivierungssperre). Am besten „Wo ist?“ vorher ausschalten lassen. "
          "Mit <b>„Trotzdem löschen und flashen“</b> geht es weiter – das wird im Verlauf vermerkt.", warn=True),
      P("Geräte-Bericht für den Kunden", h3),
      P("Auf <b>Gerät</b> neben dem Gerät <b>Bericht (PDF) …</b> drücken, Kunde, Auftrag und Fehlerbeschreibung eintragen (freiwillig) "
        "und <b>PDF erstellen</b>. Der Bericht enthält Modell, Seriennummer, Akku, Speicher, „Wo ist?“, die durchgeführten Arbeiten "
        "sowie Platz für Bemerkungen und Unterschriften. Zum Drucken oder Mailen öffnet er sich in Vorschau."),
      shot("firmware", "Firmware laden: aktuelle Firmware für jedes Modell, mit Signiert-Anzeige")]

s += [P("4. DFU- und Wiederherstellungsmodus", h2),
      P("Unter <b>DFU &amp; Wiederherstellung</b> zeigt eine Zeichnung, welche Tasten gerade zu drücken sind, und zählt die Sekunden herunter. "
        "Modell oben rechts wählen, Gerät anschließen, <b>Anleitung starten</b>."),
      steps(["<b>Wiederherstellungsmodus</b>: Bildschirm zeigt Laptop und Kabel. Geht oft auch ohne Tasten mit <b>Aktivieren</b> "
             "(Gerät dafür entsperren).",
             "<b>DFU-Modus</b>: Bildschirm bleibt schwarz. Geht nur über die Tasten. OS Studio meldet, sobald es geklappt hat.",
             "Apple-Logo erschienen? Zu lange gehalten – einfach neu versuchen.",
             "<b>Heraus &amp; neu starten</b>: Lauter, Leiser, dann Seitentaste halten, bis das Apple-Logo kommt."]),
      shot("dfu", "DFU &amp; Wiederherstellung: Tasten leuchten auf, der Ring zählt herunter")]

s += [P("5. Mac-Zustand und Mac-Bericht", h2),
      P("<b>Mac-Zustand</b> zeigt Modell, Chip, Arbeitsspeicher, Seriennummer, macOS-Version, den <b>Akku</b> (Kapazität in Prozent "
        "der ursprünglichen, Ladezyklen, Apples Bewertung) und den <b>SMART-Status der SSD</b>. Apple nennt 1000 Ladezyklen als Richtwert für MacBooks. "
        "Mit <b>Bericht (PDF) …</b> entsteht ein Mac-Bericht mit Kunde und Auftrag – praktisch vor dem Neuaufsetzen oder Verkaufen."),
      P("6. Weitere Werkzeuge", h2)]
tools = [["<b>Dock</b>", "Unten in der Mitte: alle Bereiche als Symbole. Darüber steht, wo du gerade bist; beim Drüberfahren der Name des Symbols."],
         ["<b>Etikett</b>", "<b>Etikett …</b> unter Gerät und Mac-Zustand: Kunde, Auftrag, Modell, Seriennummer und QR-Code für Gerät oder Kiste."],
         ["<b>MacTweaks</b>", "Spotlight und LaunchServices reparieren (z. B. wenn die Suche nichts findet oder Programme doppelt erscheinen) "
          "und alte Time-Machine-Backups löschen. Läuft im Terminal mit Mac-Passwort."],
         ["<b>Verlauf</b>", "Jeder Vorgang mit Datum und Ergebnis. Filtern, nach Kunde oder Auftrag suchen, als CSV für Excel/Numbers exportieren."],
         ["<b>Menüleiste</b>", "Symbol oben rechts: laufende Vorgänge und angeschlossene Geräte. Bei geschlossenem Fenster läuft OS Studio dort weiter."],
         ["<b>Mitteilungen</b>", "macOS meldet sich, wenn ein Download, USB-Stick, Flashen oder MacTweaks fertig ist – auch wenn du in einem anderen Programm bist."],
         ["<b>Chrome-Erweiterungen</b>", "Basel Begleitschein und GSX Termine › Kalender in Chrome einrichten."],
         ["<b>Einstellungen</b>", "Menüleiste, Mitteilungen, automatische Updates, Speicherort für Firmware und mehr. Website: kislab.github.io"]]
t = Table([[P(a, cell), P(b, cell)] for a, b in tools], colWidths=[4.2 * cm, 11.8 * cm])
t.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "TOP"), ("LINEBELOW", (0, 0), (-1, -2), 0.5, colors.HexColor("#E5E7EB")),
                       ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 5)]))
s += [t]

s += [P("7. Wenn etwas nicht klappt", h2)]
faq = [["Gerät erscheint nicht", "Anderes Kabel und direkt am Mac anschließen. Gesperrte Geräte geben per USB keine Daten frei – entsperren oder per Tasten in den Wiederherstellungsmodus."],
       ["Flashen bricht ab", "Über Hub oder Dock kann die Verbindung abreißen. OS Studio versucht es bis zu dreimal selbst – sonst direkt am Mac anschließen."],
       ["USB-Stick: Zugriff verweigert", "Systemeinstellungen › Datenschutz &amp; Sicherheit › Festplattenvollzugriff: Terminal einschalten, Terminal beenden, erneut starten."],
       ["Firmware „Nicht signiert“", "Apple lässt diese Version nicht mehr zu – das Gerät würde sie ablehnen. Die neueste signierte Version laden."],
       ["Fehler melden", "Hilfe › Diagnose exportieren … und die Datei mit <b>Feedback senden …</b> schicken."]]
t = Table([[P(f"<b>{a}</b>", cell), P(b, cell)] for a, b in faq], colWidths=[4.3 * cm, 11.7 * cm])
t.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "TOP"), ("LINEBELOW", (0, 0), (-1, -2), 0.5, colors.HexColor("#E5E7EB")),
                       ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 5)]))
s += [t, Spacer(1, 14), P("OS Studio · Licensed by kislab · github.com/kislab/macos-studio", small)]

doc.build(s)
print("ok", out)
