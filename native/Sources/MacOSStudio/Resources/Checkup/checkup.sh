#!/bin/bash
# OSStudio Checkup – reads the whole macOS of this Mac and looks for problems. Read-only: it changes nothing.
# No SSH: OS Studio serves this file over the cable connection; on the Mac to be checked it is fetched and run
# over that same cable (e.g. `curl -fsSL http://<kabel-adresse>/checkup | bash -s -- http://<kabel-adresse>/report "Auftrag"`).
# It writes report.json + report.html into a temp folder, shows the report full screen in OS Studio's look,
# and posts report.json back to OS Studio over the cable. Only tools on every macOS; each check fails softly.
set -u
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
POSTURL="${1:-}"; TITLE="${2:-}"              # $1: where to send the result back over the cable (optional); $2: order number/name
OUT="$(mktemp -d /tmp/osstudio-checkup.XXXXXX)"; TMP="$(mktemp -d)"; KEEP=""
trap 'rm -rf "$TMP"; [ -n "$KEEP" ] && kill "$KEEP" 2>/dev/null' EXIT
JSON="$OUT/report.json"; HTML="$OUT/report.html"

# The customer's password is the only thing needed, and only for the deeper checks (panic logs, file-system check).
# Everything runs as the logged-in user (so the full-screen report and the user's own logs are visible); only these few
# commands use sudo. If the password is not given, those checks are simply skipped – nothing else is affected.
SUDO=""
if [ -t 2 ] && sudo -v 2>/dev/null; then SUDO="sudo"; ( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) & KEEP=$!; fi

# ---- show a full-screen waiting screen right away, in OS Studio's look. It reloads itself every few seconds, so
#      the moment the report is written into the same file it turns into the result – no second window, no clicking.
if [ "${OSS_NO_OPEN:-}" != 1 ]; then
  cat >"$HTML" <<'WAIT'
<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta http-equiv="refresh" content="3">
<title>OSStudio Checkup</title><style>
:root{color-scheme:dark}html,body{height:100%}
body{margin:0;display:flex;align-items:center;justify-content:center;font:17px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;background:#1c1c1e;color:#f2f2f7;-webkit-font-smoothing:antialiased}
.box{text-align:center;max-width:540px;padding:0 24px}
.logo{width:78px;height:78px;border-radius:19px;background:linear-gradient(145deg,#0a84ff,#5e5ce6);display:flex;align-items:center;justify-content:center;font-size:40px;margin:0 auto 26px}
h1{font-size:28px;font-weight:700;margin:0 0 12px}p{color:#98989f;margin:0 0 32px;font-size:17px}
.spin{width:34px;height:34px;margin:0 auto;border:3px solid #3a3a3c;border-top-color:#0a84ff;border-radius:50%;animation:s 1s linear infinite}
@keyframes s{to{transform:rotate(360deg)}}
</style></head><body><div class="box">
<div class="logo">&#129658;</div>
<h1>macOS wird vom Support gepr&uuml;ft</h1>
<p>Einen Moment bitte &ndash; die komplette Software wird auf Probleme getestet. Es wird nur gelesen, nichts ver&auml;ndert.</p>
<div class="spin"></div>
</div></body></html>
WAIT
  open -a Safari "$HTML" 2>/dev/null || open "$HTML" 2>/dev/null || true
  sleep 1
  osascript -e 'tell application "System Events" to tell process "Safari" to set value of attribute "AXFullScreen" of front window to true' >/dev/null 2>&1 || true
fi

# ---- helpers that collect facts and results, and escape JSON safely
FACTS="$TMP/facts"; RES="$TMP/res"; : >"$FACTS"; : >"$RES"
jesc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/ /g' | awk 'BEGIN{ORS=""} {gsub(/\r/,""); print} END{print ""}' | tr '\n' ' '; }
fact() { printf '%s\t%s\n' "$(jesc "$1")" "$(jesc "$2")" >>"$FACTS"; }
# result: <group> <level good|warn|bad|info> <name> <text>
res() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(jesc "$3")" "$(jesc "$4")" >>"$RES"; }
have() { command -v "$1" >/dev/null 2>&1; }

# ---- identity (profile)
MODEL="$(sysctl -n hw.model 2>/dev/null)"
HUMAN="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Model Name/{print $2; exit}')"
SERIAL="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Serial Number/{print $2; exit}')"
CHIP="$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"; [ -n "$CHIP" ] || CHIP="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Chip/{print $2; exit}')"
CORES="$(sysctl -n hw.ncpu 2>/dev/null)"
RAM="$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))"
MACOS="$(sw_vers -productVersion 2>/dev/null) ($(sw_vers -buildVersion 2>/dev/null))"
NAME="$(scutil --get ComputerName 2>/dev/null)"
UPTIME="$(uptime 2>/dev/null | sed 's/^ *//')"
fact "Rechner" "${HUMAN:-$MODEL}"
fact "Chip / Prozessor" "${CHIP:-unbekannt}${CORES:+ · $CORES Kerne}"
fact "Arbeitsspeicher" "${RAM} GB"
fact "macOS" "$MACOS"
[ -n "$NAME" ] && fact "Name" "$NAME"

# ================= 1) Festplatte & Speicher =================
G="Festplatte & Speicher"
ROOTINFO="$(diskutil info -plist / 2>/dev/null)"
# free space
read -r CAP USED AVAIL PCT < <(df -k / 2>/dev/null | awk 'NR==2{printf "%s %s %s %s", $2,$3,$4,$5}')
if [ -n "${AVAIL:-}" ]; then
  FREEG=$(( AVAIL / 1048576 )); CAPG=$(( CAP / 1048576 )); USEPCT="${PCT%\%}"
  if [ "${USEPCT:-0}" -ge 95 ]; then L=bad; T="Nur noch ${FREEG} GB von ${CAPG} GB frei – fast voll. Das bremst macOS und kann Abstürze verursachen."
  elif [ "${USEPCT:-0}" -ge 88 ]; then L=warn; T="Noch ${FREEG} GB von ${CAPG} GB frei (${USEPCT}% belegt). Bald aufräumen."
  else L=good; T="${FREEG} GB von ${CAPG} GB frei (${USEPCT}% belegt)."; fi
  res "$G" "$L" "Freier Speicherplatz" "$T"
fi
# SMART
SMART="$(echo "$ROOTINFO" | awk -F'[<>]' '/SMARTStatus/{getline; print $3; exit}')"
if [ -n "$SMART" ]; then
  case "$SMART" in Verified) res "$G" good "SMART-Zustand der Festplatte" "Verified – die Platte meldet keine Fehler.";;
    Not\ Supported) res "$G" info "SMART-Zustand der Festplatte" "Die Platte meldet keinen SMART-Status (bei vielen internen Apple-SSDs normal).";;
    *) res "$G" bad "SMART-Zustand der Festplatte" "Meldet „$SMART“ – die Platte warnt vor einem Defekt. Daten sichern.";; esac
fi
# file system check (read-only)
FSCK="$($SUDO diskutil verifyVolume / 2>&1)"; RC=$?
if echo "$FSCK" | grep -qiE 'appears to be OK|scheint in Ordnung'; then res "$G" good "Dateisystem" "Erste Hilfe ohne Fehler – das Dateisystem ist in Ordnung."
elif [ $RC -ne 0 ] && echo "$FSCK" | grep -qiE 'could not|live|busy|not supported|konnte'; then res "$G" info "Dateisystem" "Live-Prüfung des Startvolumes nicht möglich – in der macOS-Wiederherstellung mit „Erste Hilfe“ prüfen."
elif [ $RC -ne 0 ]; then res "$G" warn "Dateisystem" "Die Prüfung meldete etwas – in der Wiederherstellung „Erste Hilfe“ laufen lassen."
fi
# Time Machine present?
if have tmutil; then LATEST="$(tmutil latestbackup 2>/dev/null)"; [ -n "$LATEST" ] && res "$G" info "Time Machine" "Letzte Sicherung: $(basename "$LATEST")"; fi

# ================= 2) System & Updates =================
G="System & Updates"
SIP="$(csrutil status 2>/dev/null | sed 's/.*status: //; s/\.$//')"
case "$SIP" in enabled) res "$G" good "Systemschutz (SIP)" "Eingeschaltet.";; disabled) res "$G" warn "Systemschutz (SIP)" "Ausgeschaltet – normalerweise sollte SIP an sein.";; "") : ;; *) res "$G" info "Systemschutz (SIP)" "$SIP";; esac
SSV="$(csrutil authenticated-root status 2>/dev/null | sed 's/.*status: //; s/\.$//')"
case "$SSV" in enabled) res "$G" good "Signiertes System (SSV)" "Das Systemvolume ist unverändert und signiert.";; disabled) res "$G" warn "Signiertes System (SSV)" "Die Signatur des Systemvolumes ist aus – das System könnte verändert sein.";; esac
# FileVault
FV="$(fdesetup status 2>/dev/null)"
echo "$FV" | grep -qi 'On\.' && res "$G" good "FileVault" "Festplattenverschlüsselung ist an."
echo "$FV" | grep -qi 'Off\.' && res "$G" info "FileVault" "Festplattenverschlüsselung ist aus."
# pending software updates (may use the network; be patient, fail softly)
UPD="$(softwareupdate -l 2>&1)"
if echo "$UPD" | grep -qiE 'No new software|Keine neuen'; then res "$G" good "macOS-Updates" "Keine ausstehenden Updates."
elif echo "$UPD" | grep -qiE '^\s*\* |Label:|Title:'; then N="$(echo "$UPD" | grep -ciE 'Label:|^\s*\* ')"; res "$G" warn "macOS-Updates" "${N} Update(s) stehen aus – unter Systemeinstellungen installieren."
else res "$G" info "macOS-Updates" "Update-Stand ließ sich nicht abfragen (kein Internet?)."; fi
# boot / startup disk
BLESS="$(bless --info --getBoot 2>/dev/null)"; [ -n "$BLESS" ] && res "$G" good "Startvolume" "Ein Startvolume ist gesetzt ($BLESS)."

# ================= 3) Apps & Schadsoftware =================
G="Apps & Schadsoftware"
GK="$(spctl --status 2>/dev/null)"
echo "$GK" | grep -qi 'assessments enabled' && res "$G" good "Gatekeeper" "Eingeschaltet – nur geprüfte Programme dürfen starten."
echo "$GK" | grep -qi 'assessments disabled' && res "$G" warn "Gatekeeper" "Ausgeschaltet – der Mac lässt ungeprüfte Programme zu."
# XProtect / MRT version (Apple's built-in malware protection)
XP="$(defaults read /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || defaults read /System/Library/CoreServices/XProtect.bundle/Contents/Info.plist CFBundleShortVersionString 2>/dev/null)"
[ -n "$XP" ] && res "$G" info "Virenschutz von Apple (XProtect)" "Stand der Liste: $XP"
# broken / unsigned apps in /Applications (check code signature, read-only)
BAD=""; CNT=0
for app in /Applications/*.app; do
  [ -d "$app" ] || continue; CNT=$((CNT+1))
  if ! codesign --verify --no-strict "$app" >/dev/null 2>&1; then B="$(basename "$app" .app)"; BAD="$BAD, $B"; fi
done
if [ -n "$BAD" ]; then res "$G" warn "App-Signaturen" "Beschädigte oder unsignierte Programme: ${BAD#, }. Neu installieren, wenn sie Probleme machen."
elif [ "$CNT" -gt 0 ]; then res "$G" good "App-Signaturen" "Alle $CNT Programme in „Programme“ sind korrekt signiert."; fi
# known adware / junk hints in LaunchAgents/Daemons (by common names)
JUNK="$(find /Library/LaunchAgents /Library/LaunchDaemons "$HOME/Library/LaunchAgents" -maxdepth 1 -type f 2>/dev/null | grep -iE 'MacKeeper|Genieo|VSearch|Conduit|Spigot|InstallMac|Advanced[Mm]ac|MyShopcoupon|search-?protect|Pcv|AuShop' )"
[ -n "$JUNK" ] && res "$G" bad "Mögliche Schadsoftware" "Verdächtige Autostarts gefunden: $(echo "$JUNK" | awk -F/ '{print $NF}' | tr '\n' ' '). Entfernen prüfen."

# ================= 4) Dienste & Logs =================
G="Dienste & Logs"
# third-party launch items (outside Apple)
LA=$(find /Library/LaunchAgents /Library/LaunchDaemons -maxdepth 1 -type f 2>/dev/null | grep -ivE '/com\.apple\.' | wc -l | tr -d ' ')
res "$G" info "Hintergrund-Dienste" "${LA} Dienst(e) von anderen Herstellern laufen beim Start mit."
# user login items
LI="$(osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null)"
[ -n "$LI" ] && res "$G" info "Anmeldeobjekte" "Beim Anmelden starten: $LI"
# crash reports (last 14 days)
CRASH=$(find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.ips' -mtime -14 2>/dev/null | wc -l | tr -d ' ')
if [ "${CRASH:-0}" -ge 20 ]; then res "$G" warn "Programmabstürze" "${CRASH} Absturzberichte in 14 Tagen – ein Programm stürzt häufig ab."
elif [ "${CRASH:-0}" -gt 0 ]; then res "$G" info "Programmabstürze" "${CRASH} Absturzbericht(e) in den letzten 14 Tagen."
else res "$G" good "Programmabstürze" "Keine Abstürze in den letzten 14 Tagen."; fi
# kernel panics
PANIC=$($SUDO find /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.panic' -mtime -30 2>/dev/null | wc -l | tr -d ' ')
if [ "${PANIC:-0}" -gt 0 ]; then res "$G" bad "Kernel-Panik (Neustart-Absturz)" "${PANIC} Panik(en) in 30 Tagen – der Mac ist von selbst neu gestartet. Oft ein Treiber- oder Hardware-Problem."
else res "$G" good "Kernel-Panik (Neustart-Absturz)" "Keine Systemabstürze in den letzten 30 Tagen."; fi

# ================= build report.json =================
{
  printf '{\n'
  printf '  "title": "%s",\n' "$(jesc "$TITLE")"
  printf '  "machine": "%s",\n' "$(jesc "${HUMAN:-$MODEL}")"
  printf '  "serial": "%s",\n' "$(jesc "$SERIAL")"
  printf '  "macos": "%s",\n' "$(jesc "$MACOS")"
  printf '  "started": "%s",\n' "$(date '+%Y-%m-%d %H:%M')"
  printf '  "facts": ['
  first=1; while IFS=$'\t' read -r n v; do [ $first = 1 ] || printf ','; first=0; printf '["%s","%s"]' "$n" "$v"; done <"$FACTS"
  printf '],\n'
  # worst level overall
  worst=good; grep -q $'\twarn\t' "$RES" && worst=warn; grep -q $'\tbad\t' "$RES" && worst=bad
  printf '  "level": "%s",\n' "$worst"
  printf '  "results": ['
  first=1; while IFS=$'\t' read -r g l n t; do [ $first = 1 ] || printf ','; first=0; printf '["%s","%s","%s","%s"]' "$(jesc "$g")" "$l" "$n" "$t"; done <"$RES"
  printf ']\n}\n'
} >"$JSON"

# ================= build report.html (OS Studio look, full screen) =================
badge() { case "$1" in good) echo '#34c759 In Ordnung';; warn) echo '#ff9f0a Hinweis';; bad) echo '#ff453a Problem';; *) echo '#8e8e93 Info';; esac; }
{
cat <<HEAD
<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>OSStudio Checkup</title><style>
:root{color-scheme:dark}*{box-sizing:border-box}
body{margin:0;font:15px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;background:#1c1c1e;color:#f2f2f7;-webkit-font-smoothing:antialiased}
.wrap{max-width:900px;margin:0 auto;padding:48px 28px 64px}
.top{display:flex;align-items:center;gap:16px;margin-bottom:6px}
.logo{width:52px;height:52px;border-radius:13px;background:linear-gradient(145deg,#0a84ff,#5e5ce6);display:flex;align-items:center;justify-content:center;font-size:26px}
h1{font-size:26px;margin:0;font-weight:700}.sub{color:#98989f;margin:2px 0 0}
.verdict{margin:22px 0 10px;padding:16px 18px;border-radius:14px;font-weight:600;display:flex;gap:10px;align-items:center}
.card{background:#2c2c2e;border:1px solid #3a3a3c;border-radius:14px;padding:16px 18px;margin:12px 0}
.card h2{font-size:13px;letter-spacing:.4px;text-transform:uppercase;color:#98989f;margin:0 0 10px}
.row{display:flex;gap:12px;padding:9px 0;border-top:1px solid #3a3a3c}.row:first-of-type{border-top:0}
.dot{width:9px;height:9px;border-radius:50%;margin-top:7px;flex:0 0 auto}
.name{font-weight:600}.text{color:#c7c7cc;font-size:14px}
.tag{margin-left:auto;font-size:11px;font-weight:700;padding:3px 9px;border-radius:20px;white-space:nowrap;align-self:flex-start}
.facts{display:grid;grid-template-columns:auto 1fr;gap:6px 18px;font-size:14px}.facts .k{color:#98989f}
.foot{color:#636366;font-size:12px;margin-top:26px;text-align:center}
</style></head><body><div class="wrap">
<div class="top"><div class="logo">🩺</div><div><h1>OSStudio&nbsp;Checkup</h1><div class="sub">Software-Prüfung der kompletten macOS-Installation</div></div></div>
HEAD
read -r COL LAB <<<"$(badge "$worst")"
case "$worst" in good) VT="Keine Probleme gefunden.";; warn) VT="Ein paar Hinweise – siehe unten.";; bad) VT="Es wurden Probleme gefunden.";; esac
printf '<div class="verdict" style="background:%s22;border:1px solid %s55;color:%s">%s</div>\n' "$COL" "$COL" "$COL" "$VT"
# facts card
printf '<div class="card"><h2>Steckbrief</h2><div class="facts">'
while IFS=$'\t' read -r n v; do printf '<div class="k">%s</div><div>%s</div>' "$n" "$v"; done <"$FACTS"
printf '</div></div>\n'
# one card per group, in fixed order
for G in "Festplatte & Speicher" "System & Updates" "Apps & Schadsoftware" "Dienste & Logs"; do
  grep -qF "$G"$'\t' "$RES" || continue
  printf '<div class="card"><h2>%s</h2>' "$G"
  while IFS=$'\t' read -r g l n t; do [ "$g" = "$G" ] || continue; read -r C LB <<<"$(badge "$l")"
    printf '<div class="row"><div class="dot" style="background:%s"></div><div><div class="name">%s</div><div class="text">%s</div></div><div class="tag" style="background:%s22;color:%s">%s</div></div>' "$C" "$n" "$t" "$C" "$C" "$LB"
  done <"$RES"
  printf '</div>\n'
done
printf '<div class="foot">Erstellt am %s · nur gelesen, es wurde nichts verändert · OSStudio Checkup</div>\n' "$(date '+%d.%m.%Y %H:%M')"
printf '</div></body></html>\n'
} >"$HTML"

# ================= send the result back to OS Studio over the cable =================
if [ -n "$POSTURL" ]; then
  curl -s --max-time 20 -X POST -H 'Content-Type: application/json' --data-binary @"$JSON" "$POSTURL" >/dev/null 2>&1 \
    && echo "Ergebnis an OS Studio gesendet." || echo "Hinweis: Ergebnis konnte nicht an OS Studio gesendet werden (Kabel noch verbunden?)."
fi

# ================= full screen (best effort) =================
# The waiting screen from the start now reloads itself into this finished report (same file). We only make sure the
# window is still open and full screen – no second window is created.
if [ "${OSS_NO_OPEN:-}" != 1 ]; then
  osascript -e 'tell application "Safari" to activate' >/dev/null 2>&1 || true
  if ! pgrep -x Safari >/dev/null 2>&1; then open -a Safari "$HTML" 2>/dev/null || open "$HTML" 2>/dev/null || true; fi
  osascript -e 'tell application "System Events" to tell process "Safari" to set value of attribute "AXFullScreen" of front window to true' >/dev/null 2>&1 || true
fi
printf 'CHECKUP-FERTIG %s\n' "$JSON"
