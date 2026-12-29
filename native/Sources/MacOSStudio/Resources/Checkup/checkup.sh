#!/bin/bash
# OSStudio Checkup – reads the whole macOS of this Mac and looks for problems. Read-only: it changes nothing.
#
# The customer runs one short command (from osstudio.shop). This script does NOT start the diagnosis on its own:
# it registers a WAITING entry in the workshop database (werkstatt.kseitz.com) with a fresh one-time token and
# then only waits. In OS Studio the workshop sees this Mac, assigns it to a location, picks which checks to run
# (single modules or everything) and starts it. Only then does this script run the chosen modules, post the
# result back to the database and finish. Nothing is installed; only the customer's password is ever needed, and
# only for the few deeper checks (file-system check, panic logs, profiles). Each check fails softly.
set -u
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin

DB="https://werkstatt.kseitz.com"
API="$DB/api/collections/software_checks/records"
TOKEN="$(uuidgen 2>/dev/null | tr 'A-Z' 'a-z' | tr -d '-')"; [ -n "$TOKEN" ] || TOKEN="$(date +%s)$$$RANDOM"
TMP="$(mktemp -d)"; KEEP=""
trap 'rm -rf "$TMP"; [ -n "$KEEP" ] && kill "$KEEP" 2>/dev/null' EXIT

# ---- helpers that collect facts and results, and escape JSON safely
FACTS="$TMP/facts"; RES="$TMP/res"; : >"$FACTS"; : >"$RES"
jesc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/ /g' | awk 'BEGIN{ORS=""} {gsub(/\r/,""); print} END{print ""}' | tr '\n' ' '; }
# like jesc, but keeps line breaks as \n and tabs as \t – for the raw per-test technician logs.
jescn() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r//g' | awk 'BEGIN{ORS=""} NR>1{printf "\\n"} {printf "%s",$0}'; }
fact() { printf '%s\t%s\n' "$(jesc "$1")" "$(jesc "$2")" >>"$FACTS"; }
# result: <group> <level good|warn|bad|info> <name> <text>. If $RAW is set, it is kept as that test's raw
# technician log (base64 in the temp file so line breaks survive the TSV; decoded when the JSON is built). Auto-cleared.
RAW=""
res() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$(jesc "$3")" "$(jesc "$4")" "$(printf '%s' "$RAW" | tail -c 6000 | base64 | tr -d '\n')" >>"$RES"
  RAW=""
}
have() { command -v "$1" >/dev/null 2>&1; }
# a short progress line for the customer's terminal
step() { printf '  • %s …\n' "$1"; }
# pull a top-level "key":"value" string out of a flat PocketBase JSON record
jget() { printf '%s' "$1" | sed -n 's/.*"'"$2"'":"\([^"]*\)".*/\1/p' | head -1; }
# Run a command with a hard time limit (macOS has no `timeout`): print its stdout, never hang the whole check.
tmo() { local s=$1; shift; "$@" & local p=$!
  ( sleep "$s"; kill -TERM "$p" 2>/dev/null; sleep 3; kill -KILL "$p" 2>/dev/null ) >/dev/null 2>&1 & local w=$!
  wait "$p" 2>/dev/null; local rc=$?; kill "$w" 2>/dev/null; wait "$w" 2>/dev/null; return $rc; }

# ---- identity (profile) – always collected, so the workshop sees which Mac is waiting
MODEL="$(sysctl -n hw.model 2>/dev/null)"
HUMAN="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Model Name/{print $2; exit}')"
SERIAL="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Serial Number/{print $2; exit}')"
CHIP="$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"; [ -n "$CHIP" ] || CHIP="$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Chip/{print $2; exit}')"
CORES="$(sysctl -n hw.ncpu 2>/dev/null)"
RAM="$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))"
MACOS="$(sw_vers -productVersion 2>/dev/null) ($(sw_vers -buildVersion 2>/dev/null))"
NAME="$(scutil --get ComputerName 2>/dev/null)"
MACHINE="${HUMAN:-$MODEL}"

# ================= register and wait for the workshop to start the diagnosis =================
printf '\n'
printf '  OS Studio · Checkup\n'
printf '  Das Checkup-Skript wird ausgeführt – einen Moment bitte.\n'
printf '  Es wird nur gelesen, nichts verändert; nichts wird installiert.\n'
printf '\n'
printf 'Verbinde mit der Werkstatt … '
REG="$(curl -fsS --max-time 25 -X POST -H 'Content-Type: application/json' \
  --data "{\"state\":\"waiting\",\"location\":\"\",\"token\":\"$TOKEN\",\"title\":\"\",\"machine\":\"$(jesc "$MACHINE")\",\"serial\":\"$(jesc "$SERIAL")\",\"macos\":\"$(jesc "$MACOS")\"}" \
  "$API" 2>/dev/null)"
ID="$(jget "$REG" id)"
if [ -z "$ID" ]; then
  printf '\nFehler: Verbindung zur Werkstatt nicht möglich. Bitte Internetverbindung prüfen und erneut versuchen.\n'
  exit 1
fi
printf 'angemeldet.\n'
printf 'Bitte dieses Fenster offen lassen. Die Werkstatt startet die Prüfung gleich …\n'

# ---- ask for the password up front, BEFORE the window opens, so the deeper read-only checks can run.
# A native dialog; without it only the few deep checks are skipped. The keep-alive loop holds sudo during the wait.
SUDO=""
PW="$(/usr/bin/osascript \
  -e 'display dialog "Für die vollständige Prüfung einmal das Passwort dieses Macs eingeben. Es wird nur gelesen, nichts verändert. Ohne Passwort werden einige Tiefen-Prüfungen übersprungen." with title "OS Studio · Checkup" default answer "" with hidden answer with icon note buttons {"Überspringen","OK"} default button "OK" cancel button "Überspringen"' \
  -e 'text returned of result' 2>/dev/null)"
if [ -n "$PW" ] && printf '%s\n' "$PW" | /usr/bin/sudo -S -p '' -v 2>/dev/null; then
  SUDO="sudo"; ( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) & KEEP=$!
elif sudo -n -v 2>/dev/null; then
  SUDO="sudo"; ( while kill -0 $$ 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) & KEEP=$!
fi
unset PW

# ---- open the native full-screen status window (OS Studio look). It is a small, signed universal program
# downloaded from the latest release; it only displays the live state of this record (via its token) and never
# shows the findings. Best-effort: if the download or GUI fails, the terminal still shows everything.
VIEWER="$TMP/checkup-viewer"
if curl -fsSL --max-time 45 "https://github.com/kislab/macos-studio/releases/latest/download/checkup-viewer" -o "$VIEWER" 2>/dev/null && [ -s "$VIEWER" ]; then
  chmod +x "$VIEWER" 2>/dev/null
  xattr -c "$VIEWER" 2>/dev/null   # remove the download quarantine so it opens without a Gatekeeper warning
  "$VIEWER" "$ID" "$TOKEN" >/dev/null 2>&1 &
  disown 2>/dev/null || true
  printf 'Ein Fenster mit dem Prüf-Status wurde geöffnet.\n'
fi

REC=""; STATE="waiting"; TESTS=""
# poll politely for up to ~30 minutes
i=0
while [ $i -lt 450 ]; do
  REC="$(curl -fsS --max-time 20 "$API/$ID?token=$TOKEN" 2>/dev/null)" || { printf 'Die Prüfung wurde in der Werkstatt abgebrochen.\n'; exit 0; }
  STATE="$(jget "$REC" state)"
  case "$STATE" in
    running) break;;
    done) printf 'Die Prüfung ist bereits abgeschlossen.\n'; exit 0;;
    ended) printf 'Die Werkstatt hat die Sitzung beendet. Dieser Mac ist sauber – das Fenster kann geschlossen werden.\n'; exit 0;;
  esac
  i=$((i+1)); sleep 4
done
if [ "$STATE" != running ]; then printf 'Zeitüberschreitung – die Werkstatt hat die Prüfung nicht gestartet. Bitte erneut versuchen.\n'; exit 0; fi

TESTS="$(jget "$REC" tests)"
# which modules to run: "all"/empty = everything, else a comma list of group numbers 1…7
want() { case "$TESTS" in ""|all|ALL) return 0;; esac; case ",$TESTS," in *",$1,"*) return 0;; esac; return 1; }

printf '\nDie Werkstatt hat die Prüfung gestartet. Die ausgewählten Bereiche werden jetzt geprüft.\n'
printf 'Das dauert meist ein bis zwei Minuten – bitte warten:\n\n'
# Das Passwort (für die wenigen Tiefen-Prüfungen) wurde bereits ganz oben vor dem Fenster abgefragt → $SUDO.

fact "Rechner" "$MACHINE"
fact "Chip / Prozessor" "${CHIP:-unbekannt}${CORES:+ · $CORES Kerne}"
fact "Arbeitsspeicher" "${RAM} GB"
fact "macOS" "$MACOS"
[ -n "$NAME" ] && fact "Name" "$NAME"

# ================= 1) Festplatte & Speicher =================
if want 1; then
G="Festplatte & Speicher"
step "$G"
ROOTINFO="$(diskutil info -plist / 2>/dev/null)"
# free space
read -r CAP USED AVAIL PCT < <(df -k / 2>/dev/null | awk 'NR==2{printf "%s %s %s %s", $2,$3,$4,$5}')
if [ -n "${AVAIL:-}" ]; then
  FREEG=$(( AVAIL / 1048576 )); CAPG=$(( CAP / 1048576 )); USEPCT="${PCT%\%}"
  if [ "${USEPCT:-0}" -ge 95 ]; then L=bad; T="Nur noch ${FREEG} GB von ${CAPG} GB frei – fast voll. Das bremst macOS und kann Abstürze verursachen."
  elif [ "${USEPCT:-0}" -ge 88 ]; then L=warn; T="Noch ${FREEG} GB von ${CAPG} GB frei (${USEPCT}% belegt). Bald aufräumen."
  else L=good; T="${FREEG} GB von ${CAPG} GB frei (${USEPCT}% belegt)."; fi
  RAW="$(df -h / 2>&1)"
  res "$G" "$L" "Freier Speicherplatz" "$T"
fi
# SMART
SMART="$(echo "$ROOTINFO" | awk -F'[<>]' '/SMARTStatus/{getline; print $3; exit}')"
if [ -n "$SMART" ]; then
  RAW="$(diskutil info / 2>&1)"
  case "$SMART" in Verified) res "$G" good "SMART-Zustand der Festplatte" "Verified – die Platte meldet keine Fehler.";;
    Not\ Supported) res "$G" info "SMART-Zustand der Festplatte" "Die Platte meldet keinen SMART-Status (bei vielen internen Apple-SSDs normal).";;
    *) res "$G" bad "SMART-Zustand der Festplatte" "Meldet „$SMART“ – die Platte warnt vor einem Defekt. Daten sichern.";; esac
fi
# file system check (read-only)
FSCK="$(tmo 60 $SUDO diskutil verifyVolume / 2>&1)"; RC=$?
RAW="$FSCK"
if echo "$FSCK" | grep -qiE 'appears to be OK|scheint in Ordnung'; then res "$G" good "Dateisystem" "Erste Hilfe ohne Fehler – das Dateisystem ist in Ordnung."
elif [ $RC -ne 0 ] && echo "$FSCK" | grep -qiE 'could not|live|busy|not supported|konnte'; then res "$G" info "Dateisystem" "Live-Prüfung des Startvolumes nicht möglich – in der macOS-Wiederherstellung mit „Erste Hilfe“ prüfen."
elif [ $RC -ne 0 ]; then res "$G" warn "Dateisystem" "Die Prüfung meldete etwas – in der Wiederherstellung „Erste Hilfe“ laufen lassen."
fi
# Time Machine present + age of the last backup
if have tmutil; then LATEST="$(tmutil latestbackup 2>/dev/null)"
  RAW="$(printf 'latestbackup: %s\n' "$LATEST"; tmutil destinationinfo 2>&1)"
  if [ -n "$LATEST" ]; then
    BN="$(basename "$LATEST")"
    STAMP="$(printf '%s' "$BN" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}' | head -1)"
    BTS="$(date -j -f '%Y-%m-%d-%H%M%S' "$STAMP" +%s 2>/dev/null)"
    if [ -n "$BTS" ]; then AGE=$(( ( $(date +%s) - BTS ) / 86400 ))
      if [ "$AGE" -ge 30 ]; then res "$G" warn "Time Machine" "Letzte Sicherung vor ${AGE} Tagen – so lange ohne Backup ist riskant. Time Machine prüfen."
      elif [ "$AGE" -ge 7 ]; then res "$G" info "Time Machine" "Letzte Sicherung vor ${AGE} Tagen."
      else res "$G" good "Time Machine" "Aktuelle Sicherung vorhanden (vor ${AGE} Tag(en))."; fi
    else res "$G" info "Time Machine" "Letzte Sicherung: $BN"; fi
  fi
fi
# Spotlight index (a disabled/broken index = "search finds nothing")
MDU="$(mdutil -s / 2>/dev/null)"
RAW="$MDU"
if printf '%s' "$MDU" | grep -qi 'Indexing enabled'; then res "$G" good "Spotlight-Suche" "Der Suchindex ist aktiv – die Suche funktioniert."
elif printf '%s' "$MDU" | grep -qi 'disabled'; then res "$G" warn "Spotlight-Suche" "Die Spotlight-Suche ist ausgeschaltet – findet nichts. Mit „sudo mdutil -i on /“ wieder einschalten."; fi
# local Time Machine snapshots (quietly take up space on a full disk)
if have tmutil; then SNAPS="$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple.TimeMachine')"
  RAW="$(tmutil listlocalsnapshots / 2>&1)"
  if [ "${SNAPS:-0}" -ge 10 ]; then res "$G" warn "Lokale Schnappschüsse" "${SNAPS} lokale Time-Machine-Schnappschüsse belegen Platz. macOS löscht sie bei Bedarf; bei knappem Speicher mit „tmutil thinlocalsnapshots /“ aufräumen."
  elif [ "${SNAPS:-0}" -gt 0 ]; then res "$G" info "Lokale Schnappschüsse" "${SNAPS} lokale Time-Machine-Schnappschüsse (werden bei Bedarf automatisch gelöscht)."; fi
fi
fi

# ================= 2) System & Updates =================
if want 2; then
G="System & Updates"
step "$G"
SIP="$(csrutil status 2>/dev/null | sed 's/.*status: //; s/\.$//')"
RAW="$(csrutil status 2>&1)"
case "$SIP" in enabled) res "$G" good "Systemschutz (SIP)" "Eingeschaltet.";; disabled) res "$G" warn "Systemschutz (SIP)" "Ausgeschaltet – normalerweise sollte SIP an sein.";; "") : ;; *) res "$G" info "Systemschutz (SIP)" "$SIP";; esac
SSV="$(csrutil authenticated-root status 2>/dev/null | sed 's/.*status: //; s/\.$//')"
RAW="$(csrutil authenticated-root status 2>&1)"
case "$SSV" in enabled) res "$G" good "Signiertes System (SSV)" "Das Systemvolume ist unverändert und signiert.";; disabled) res "$G" warn "Signiertes System (SSV)" "Die Signatur des Systemvolumes ist aus – das System könnte verändert sein.";; esac
# FileVault
FV="$(fdesetup status 2>/dev/null)"
RAW="$FV"
echo "$FV" | grep -qi 'On\.' && res "$G" good "FileVault" "Festplattenverschlüsselung ist an."
RAW="$FV"
echo "$FV" | grep -qi 'Off\.' && res "$G" info "FileVault" "Festplattenverschlüsselung ist aus."
# pending software updates (may use the network; be patient, fail softly)
UPD="$(tmo 35 softwareupdate -l 2>&1)"
RAW="$UPD"
if echo "$UPD" | grep -qiE 'No new software|Keine neuen'; then res "$G" good "macOS-Updates" "Keine ausstehenden Updates."
elif echo "$UPD" | grep -qiE '^\s*\* |Label:|Title:'; then N="$(echo "$UPD" | grep -ciE 'Label:|^\s*\* ')"; res "$G" warn "macOS-Updates" "${N} Update(s) stehen aus – unter Systemeinstellungen installieren."
else res "$G" info "macOS-Updates" "Update-Stand ließ sich nicht abfragen (kein Internet?)."; fi
# boot / startup disk
BLESS="$(bless --info --getBoot 2>/dev/null)"; RAW="$BLESS"; [ -n "$BLESS" ] && res "$G" good "Startvolume" "Ein Startvolume ist gesetzt ($BLESS)."
# system clock (a wrong date breaks updates and secure connections)
YEAR="$(date +%Y 2>/dev/null)"
RAW="$(date 2>&1)"
if [ -n "$YEAR" ] && [ "$YEAR" -lt 2024 ] 2>/dev/null; then res "$G" warn "Systemuhr" "Die Uhr steht auf Jahr $YEAR – ein falsches Datum bricht Updates und sichere Verbindungen. In den Einstellungen „Datum & Uhrzeit automatisch“ einschalten."; fi
# device management (MDM) / configuration profiles – common on second-hand Macs
ENR="$(profiles status -type enrollment 2>/dev/null)"
RAW="$ENR"
if echo "$ENR" | grep -qi 'MDM enrollment:.*Yes'; then res "$G" warn "Geräteverwaltung (MDM)" "Dieser Mac ist in einer Geräteverwaltung angemeldet. Bei einem Gebraucht- oder Privatgerät entfernen lassen – sonst setzt die Verwaltung Einschränkungen."
elif echo "$ENR" | grep -qi 'MDM enrollment:.*No'; then res "$G" good "Geräteverwaltung (MDM)" "Nicht in einer Geräteverwaltung – frei nutzbar."; fi
fi

# ================= 3) Leistung & Hardware =================
if want 3; then
G="Leistung & Hardware"
step "$G"
# battery (laptops): condition + cycles + max capacity
PWR="$(system_profiler SPPowerDataType 2>/dev/null)"
RAW="$PWR"
if echo "$PWR" | grep -qi 'Cycle Count'; then
  CYC="$(echo "$PWR" | awk -F': ' '/Cycle Count/{gsub(/ /,"",$2); print $2; exit}')"
  COND="$(echo "$PWR" | awk -F': ' '/Condition/{print $2; exit}')"
  MAXCAP="$(echo "$PWR" | awk -F': ' '/Maximum Capacity/{gsub(/ /,"",$2); print $2; exit}')"
  EXTRA=""; [ -n "$CYC" ] && EXTRA="${CYC} Ladezyklen"; [ -n "$MAXCAP" ] && EXTRA="${EXTRA:+$EXTRA, }max. Kapazität ${MAXCAP}"
  case "$COND" in
    Normal) res "$G" good "Akku" "Zustand normal${EXTRA:+ · $EXTRA}.";;
    ""|*Unknown*) [ -n "$EXTRA" ] && res "$G" info "Akku" "$EXTRA.";;
    *) res "$G" warn "Akku" "Zustand „$COND“ – Akku bald tauschen${EXTRA:+ · $EXTRA}.";;
  esac
fi
# memory pressure / swap usage (a lot of swapping = slow Mac, often too little RAM)
SWAP="$(sysctl -n vm.swapusage 2>/dev/null)"
USEDSWAP="$(printf '%s' "$SWAP" | sed -n 's/.*used = \([0-9.]*\)\([MG]\).*/\1\2/p')"
RAW="vm.swapusage: $SWAP"
if [ -n "$USEDSWAP" ]; then
  UNIT="${USEDSWAP: -1}"; NUM="${USEDSWAP%?}"; INT="${NUM%.*}"
  if [ "$UNIT" = G ] && [ "${INT:-0}" -ge 4 ] 2>/dev/null; then res "$G" warn "Arbeitsspeicher" "Starke Auslagerung (${USEDSWAP} auf der Platte) – der Arbeitsspeicher ist oft zu knapp, das bremst. Mehr RAM oder weniger Programme gleichzeitig."
  elif [ "$UNIT" = G ] && [ "${INT:-0}" -ge 1 ] 2>/dev/null; then res "$G" info "Arbeitsspeicher" "Etwas Auslagerung (${USEDSWAP}) – bei vielen offenen Programmen normal."
  else res "$G" good "Arbeitsspeicher" "Kaum Auslagerung – genug Arbeitsspeicher für die aktuelle Last."; fi
fi
# thermal pressure / CPU throttling (dust, blocked fans, failing cooling)
THERM="$(pmset -g therm 2>/dev/null)"
LIM="$(printf '%s' "$THERM" | sed -n 's/.*CPU_Speed_Limit[^0-9]*\([0-9]*\).*/\1/p' | head -1)"
RAW="${THERM:-keine Angaben (pmset -g therm)}"
if [ -n "$LIM" ] && [ "$LIM" -lt 100 ] 2>/dev/null; then res "$G" warn "Temperatur / Drosselung" "Die CPU wird gerade auf ${LIM}% gedrosselt – meist zu warm (Staub, Lüfter, Kühlung). Lüftung prüfen."
elif [ -n "$LIM" ]; then res "$G" good "Temperatur / Drosselung" "Keine Hitze-Drosselung – die CPU läuft mit voller Leistung."; fi
# a process that uses a lot of CPU right now (snapshot)
TOPCPU="$(ps -Aceo pcpu,comm 2>/dev/null | sort -rn | awk 'NR==1 && $1+0>=50 {c=$1; $1=""; sub(/^ /,""); print $0" ("int(c)"%)"}')"
RAW="$(ps -Aceo pcpu,comm 2>/dev/null | sort -rn | head -8)"
[ -n "$TOPCPU" ] && res "$G" info "CPU-Last" "Verbraucht gerade viel Prozessorleistung: $TOPCPU. Wenn das anhält, dieses Programm ansehen."
# uptime (a very long run often explains slowness)
BOOT="$(sysctl -n kern.boottime 2>/dev/null | grep -oE 'sec = [0-9]+' | head -1 | grep -oE '[0-9]+')"
RAW="$(uptime 2>&1)"
if [ -n "$BOOT" ]; then NOW="$(date +%s)"; UPDAYS=$(( (NOW - BOOT) / 86400 ))
  if [ "$UPDAYS" -ge 30 ]; then res "$G" info "Laufzeit" "Seit ${UPDAYS} Tagen nicht neu gestartet – ein Neustart räumt Arbeitsspeicher und Dienste auf."; fi
fi
fi

# ================= 4) Apps & Schadsoftware =================
if want 4; then
G="Apps & Schadsoftware"
step "$G"
GK="$(spctl --status 2>/dev/null)"
RAW="$GK"
echo "$GK" | grep -qi 'assessments enabled' && res "$G" good "Gatekeeper" "Eingeschaltet – nur geprüfte Programme dürfen starten."
RAW="$GK"
echo "$GK" | grep -qi 'assessments disabled' && res "$G" warn "Gatekeeper" "Ausgeschaltet – der Mac lässt ungeprüfte Programme zu."
# XProtect version (Apple's built-in malware protection)
XP="$(defaults read /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || defaults read /System/Library/CoreServices/XProtect.bundle/Contents/Info.plist CFBundleShortVersionString 2>/dev/null)"
RAW="XProtect CFBundleShortVersionString: ${XP:-<unbekannt>}"
[ -n "$XP" ] && res "$G" info "Virenschutz von Apple (XProtect)" "Stand der Liste: $XP"
# Rosetta (Apple Silicon only): needed to run Intel programs
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then
  RAW="$(ls -l /Library/Apple/usr/libexec/oah/libRosettaRuntime 2>&1)"
  if [ -f /Library/Apple/usr/libexec/oah/libRosettaRuntime ]; then res "$G" good "Rosetta (Intel-Programme)" "Installiert – ältere Intel-Programme laufen auf diesem Apple-Silicon-Mac."
  else res "$G" info "Rosetta (Intel-Programme)" "Nicht installiert – Intel-Programme laufen erst nach der Installation (macOS fragt beim ersten Start automatisch)."; fi
fi
# broken / unsigned apps in /Applications (check code signature, read-only)
BAD=""; CNT=0; CUT=0; SECONDS=0
for app in /Applications/*.app; do
  [ -d "$app" ] || continue
  if [ "$SECONDS" -ge 25 ]; then CUT=1; break; fi
  CNT=$((CNT+1))
  if ! codesign --verify --no-strict "$app" >/dev/null 2>&1; then B="$(basename "$app" .app)"; BAD="$BAD, $B"; fi
done
RAW="Geprüfte Programme in /Applications: $CNT$([ "$CUT" = 1 ] && printf ' (nach 25 s abgekürzt)')${BAD:+
Beschädigt/unsigniert:${BAD}}"
if [ -n "$BAD" ]; then res "$G" warn "App-Signaturen" "Beschädigte oder unsignierte Programme: ${BAD#, }. Neu installieren, wenn sie Probleme machen."
elif [ "$CUT" = 1 ] && [ "$CNT" -gt 0 ]; then res "$G" good "App-Signaturen" "Die ersten $CNT Programme in „Programme“ sind korrekt signiert (Prüfung nach 25 s abgekürzt)."
elif [ "$CNT" -gt 0 ]; then res "$G" good "App-Signaturen" "Alle $CNT Programme in „Programme“ sind korrekt signiert."; fi
# known adware / junk hints in LaunchAgents/Daemons (by common names)
JUNK="$(find /Library/LaunchAgents /Library/LaunchDaemons "$HOME/Library/LaunchAgents" -maxdepth 1 -type f 2>/dev/null | grep -iE 'MacKeeper|Genieo|VSearch|Conduit|Spigot|InstallMac|Advanced[Mm]ac|MyShopcoupon|search-?protect|Pcv|AuShop' )"
RAW="${JUNK:-keine verdächtigen Autostarts gefunden}"
[ -n "$JUNK" ] && res "$G" bad "Mögliche Schadsoftware" "Verdächtige Autostarts gefunden: $(echo "$JUNK" | awk -F/ '{print $NF}' | tr '\n' ' '). Entfernen prüfen."
fi

# ================= 5) Dienste & Logs =================
if want 5; then
G="Dienste & Logs"
step "$G"
# third-party launch items (outside Apple)
LA=$(find /Library/LaunchAgents /Library/LaunchDaemons -maxdepth 1 -type f 2>/dev/null | grep -ivE '/com\.apple\.' | wc -l | tr -d ' ')
RAW="$(find /Library/LaunchAgents /Library/LaunchDaemons -maxdepth 1 -type f 2>/dev/null | grep -ivE '/com\.apple\.')"
res "$G" info "Hintergrund-Dienste" "${LA} Dienst(e) von anderen Herstellern laufen beim Start mit."
# background services that keep failing (last exit code not 0)
FAILED="$(launchctl list 2>/dev/null | awk 'NR>1 && $2!="0" && $2!="-" && $1=="-" {print $3}' | grep -ivE '^com\.apple\.' | head -6 | tr '\n' ' ')"
RAW="$(launchctl list 2>/dev/null | awk 'NR==1 || (NR>1 && $2!="0" && $2!="-" && $1=="-")' | grep -ivE 'com\.apple\.')"
[ -n "$FAILED" ] && res "$G" warn "Dienste mit Fehlern" "Diese Hintergrund-Dienste sind zuletzt mit einem Fehler beendet worden: ${FAILED}. Oft Reste alter Programme."
# third-party system extensions (modern replacement for kernel extensions)
SYSEXT="$(systemextensionsctl list 2>/dev/null | grep -icE 'activated enabled' )"
RAW="$(systemextensionsctl list 2>&1)"
[ "${SYSEXT:-0}" -gt 0 ] && res "$G" info "System-Erweiterungen" "${SYSEXT} aktive System-Erweiterung(en) von anderen Herstellern (z. B. VPN, Virenschutz, Treiber)."
# user login items
LI="$(osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null)"
RAW="Anmeldeobjekte: ${LI:-<keine>}"
[ -n "$LI" ] && res "$G" info "Anmeldeobjekte" "Beim Anmelden starten: $LI"
# crash reports (last 14 days)
CRASH=$(find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.ips' -mtime -14 2>/dev/null | wc -l | tr -d ' ')
RAW="$(find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.ips' -mtime -14 2>/dev/null | sed 's#.*/##' | head -30)"
if [ "${CRASH:-0}" -ge 20 ]; then res "$G" warn "Programmabstürze" "${CRASH} Absturzberichte in 14 Tagen – ein Programm stürzt häufig ab."
elif [ "${CRASH:-0}" -gt 0 ]; then res "$G" info "Programmabstürze" "${CRASH} Absturzbericht(e) in den letzten 14 Tagen."
else res "$G" good "Programmabstürze" "Keine Abstürze in den letzten 14 Tagen."; fi
# kernel panics
PANIC=$($SUDO find /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.panic' -mtime -30 2>/dev/null | wc -l | tr -d ' ')
RAW="$($SUDO find /Library/Logs/DiagnosticReports -maxdepth 1 -name '*.panic' -mtime -30 2>/dev/null | sed 's#.*/##')"
if [ "${PANIC:-0}" -gt 0 ]; then res "$G" bad "Kernel-Panik (Neustart-Absturz)" "${PANIC} Panik(en) in 30 Tagen – der Mac ist von selbst neu gestartet. Oft ein Treiber- oder Hardware-Problem."
else res "$G" good "Kernel-Panik (Neustart-Absturz)" "Keine Systemabstürze in den letzten 30 Tagen."; fi
fi

# ================= 6) Sicherheit vor Übergabe =================
if want 6; then
# Everything a technician should check before giving a Mac back to the customer. Read-only.
G="Sicherheit vor Übergabe"
step "$G"
# Firewall (should be on before handover)
FW="$(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null | grep -oE 'State = [0-9]' | grep -oE '[0-9]$')"
[ -n "$FW" ] || FW="$(defaults read /Library/Preferences/com.apple.alf globalstate 2>/dev/null || $SUDO defaults read /Library/Preferences/com.apple.alf globalstate 2>/dev/null)"
RAW="$(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>&1; printf 'alf globalstate = %s\n' "$FW")"
case "$FW" in
  1|2) res "$G" good "Firewall" "Eingeschaltet – blockt ungebetene Verbindungen von außen.";;
  0) res "$G" warn "Firewall" "Ausgeschaltet. Vor der Rückgabe unter „Einstellungen › Netzwerk › Firewall“ einschalten.";;
esac
# Automatic login (no password at startup = anyone can use the Mac)
AUTOUSER="$(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || $SUDO defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null)"
RAW="autoLoginUser = ${AUTOUSER:-<nicht gesetzt>}"
if [ -n "$AUTOUSER" ]; then res "$G" warn "Automatische Anmeldung" "Der Mac meldet „$AUTOUSER“ ohne Passwort an. Vor der Rückgabe ausschalten (Einstellungen › Benutzer & Gruppen › Anmeldeoptionen)."
else res "$G" good "Automatische Anmeldung" "Aus – beim Start wird ein Passwort verlangt."; fi
# Guest account
GUEST="$(defaults read /Library/Preferences/com.apple.loginwindow GuestEnabled 2>/dev/null || $SUDO defaults read /Library/Preferences/com.apple.loginwindow GuestEnabled 2>/dev/null)"
RAW="GuestEnabled = ${GUEST:-<nicht gesetzt>}"
[ "$GUEST" = 1 ] && res "$G" warn "Gastkonto" "Das Gastkonto ist aktiv. Wenn nicht gewünscht, in den Einstellungen abschalten."
# Admin accounts (so no forgotten extra admin stays on a handed-over Mac)
ADMINS="$(dscl . -read /Groups/admin GroupMembership 2>/dev/null | sed 's/^GroupMembership: //' | tr ' ' '\n' | grep -vE '^$|^root$' | tr '\n' ' ' | sed 's/ *$//')"
NADMIN="$(printf '%s' "$ADMINS" | wc -w | tr -d ' ')"
RAW="admin GroupMembership: ${ADMINS:-<keine>}"
if [ "${NADMIN:-0}" -ge 2 ]; then res "$G" info "Administratoren" "${NADMIN} Konten mit Administratorrechten: ${ADMINS}. Vor der Rückgabe prüfen, ob alle gewollt sind."
elif [ "${NADMIN:-0}" -eq 1 ]; then res "$G" good "Administratoren" "Ein Administrator-Konto ($ADMINS)."; fi
# Remote access (SSH, Screen Sharing) – should be off before handover. Needs the password; skipped cleanly without it.
if [ -n "$SUDO" ]; then
  RL="$($SUDO systemsetup -getremotelogin 2>/dev/null)"
  RAW="$RL"
  echo "$RL" | grep -qi 'On'  && res "$G" warn "Entfernte Anmeldung (SSH)" "Eingeschaltet – der Mac ist über SSH erreichbar. Vor der Rückgabe ausschalten."
  RAW="$RL"
  echo "$RL" | grep -qi 'Off' && res "$G" good "Entfernte Anmeldung (SSH)" "Aus."
  if $SUDO launchctl print-disabled system 2>/dev/null | grep -E '"com\.apple\.screensharing"' | grep -qi 'false'; then
    RAW="$($SUDO launchctl print-disabled system 2>/dev/null | grep -i screensharing)"
    res "$G" warn "Bildschirmfreigabe" "Eingeschaltet – andere können den Bildschirm fernsteuern. Vor der Rückgabe ausschalten."
  fi
else
  res "$G" info "Fernzugriff" "Fernzugriff (SSH, Bildschirmfreigabe) nicht geprüft – dafür wird das Passwort gebraucht."
fi
fi

# ================= 7) Netzwerk & Werbe-Spuren =================
if want 7; then
# Traces that advertising/unwanted software leaves in the network settings. Read-only.
G="Netzwerk & Werbe-Spuren"
step "$G"
# /etc/hosts – adware often redirects domains here
HOSTS="$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' /etc/hosts 2>/dev/null | grep -viE '127\.0\.0\.1[[:space:]]+localhost|::1[[:space:]]+localhost|255\.255\.255\.255[[:space:]]+broadcasthost|fe80::1%lo0' | grep -E '^[[:space:]]*[0-9a-fA-F.:]')"
NHOSTS="$(printf '%s\n' "$HOSTS" | grep -c . )"
RAW="eigene Einträge in /etc/hosts:${HOSTS:+
$HOSTS}"
if [ "${NHOSTS:-0}" -ge 1 ]; then
  SAMPLE="$(printf '%s\n' "$HOSTS" | awk '{print $2}' | grep . | head -5 | tr '\n' ' ')"
  res "$G" warn "Hosts-Datei" "${NHOSTS} eigene Einträge in /etc/hosts (z. B. ${SAMPLE}). Werbe-/Schadsoftware lenkt darüber Adressen um – prüfen, ob gewollt."
else res "$G" good "Hosts-Datei" "Keine umgeleiteten Adressen in /etc/hosts."; fi
# system-wide proxy (adware installs a proxy to inject ads)
PROXY="$(scutil --proxy 2>/dev/null)"
RAW="$PROXY"
if echo "$PROXY" | grep -qE '(HTTPEnable|HTTPSEnable|ProxyAutoConfigEnable)[[:space:]]*:[[:space:]]*1'; then
  PURL="$(echo "$PROXY" | awk -F': ' '/ProxyAutoConfigURLString/{print $2; exit}')"
  res "$G" warn "Proxy" "Ein Netzwerk-Proxy ist aktiv${PURL:+ ($PURL)}. Wenn keine Firma einen Proxy vorgibt, ist das oft eingeschleuste Werbung – abschalten."
else res "$G" good "Proxy" "Kein Proxy gesetzt – der Datenverkehr läuft direkt."; fi
# DNS servers (hijacked DNS redirects whole domains)
DNS="$(scutil --dns 2>/dev/null | awk '/nameserver\[/{print $3}' | sort -u | grep -vE '^$' | tr '\n' ' ' | sed 's/ *$//')"
RAW="$(scutil --dns 2>&1)"
if [ -n "$DNS" ]; then
  case " $DNS " in
    *" 127.0.0.1 "*|*" ::1 "*) res "$G" info "DNS-Server" "Ein lokaler DNS-Dienst läuft ($DNS) – oft ein Werbe-/Inhaltsfilter. Prüfen, ob gewollt.";;
    *) res "$G" info "DNS-Server" "Namensauflösung über: $DNS.";;
  esac
fi
# login hook (classic adware trick: run a script at every login)
LHOOK="$(defaults read /Library/Preferences/com.apple.loginwindow LoginHook 2>/dev/null || $SUDO defaults read /Library/Preferences/com.apple.loginwindow LoginHook 2>/dev/null)"
RAW="LoginHook = ${LHOOK:-<keiner>}"
[ -n "$LHOOK" ] && res "$G" warn "Login-Skript" "Beim Anmelden wird ein Skript ausgeführt: $LHOOK. Alte Werbe-Software nutzt das – prüfen."
# configuration profiles (can silently set proxy/DNS/restrictions) – needs the password
if [ -n "$SUDO" ]; then
  PROF="$($SUDO profiles list -all 2>/dev/null | grep -ciE 'attribute: name')"
  RAW="$($SUDO profiles list -all 2>&1)"
  [ "${PROF:-0}" -gt 0 ] && res "$G" info "Konfigurationsprofile" "${PROF} Konfigurationsprofil(e) installiert. Bei einem Privatgerät prüfen – Profile können Proxy, DNS und Einschränkungen setzen."
fi
fi

# ================= build the result and send it to the workshop database =================
worst=good; grep -q $'\twarn\t' "$RES" && worst=warn; grep -q $'\tbad\t' "$RES" && worst=bad
DATA="$TMP/data.json"
{
  printf '{"facts":['
  first=1; while IFS=$'\t' read -r n v; do [ $first = 1 ] || printf ','; first=0; printf '["%s","%s"]' "$n" "$v"; done <"$FACTS"
  printf '],"results":['
  first=1; while IFS=$'\t' read -r g l n t lg; do [ $first = 1 ] || printf ','; first=0; printf '["%s","%s","%s","%s","%s"]' "$(jesc "$g")" "$l" "$n" "$t" "$(jescn "$(printf '%s' "$lg" | base64 -D 2>/dev/null)")"; done <"$RES"
  printf ']}'
} >"$DATA"

BODY="$TMP/body.json"
{
  printf '{"state":"done","level":"%s","machine":"%s","serial":"%s","macos":"%s","data":' "$worst" "$(jesc "$MACHINE")" "$(jesc "$SERIAL")" "$(jesc "$MACOS")"
  cat "$DATA"
  printf '}'
} >"$BODY"

if curl -fsS --max-time 30 -X PATCH -H 'Content-Type: application/json' --data-binary @"$BODY" "$API/$ID?token=$TOKEN" >/dev/null 2>&1; then
  printf 'Fertig. Das Ergebnis liegt jetzt in der Werkstatt.\n'
  printf 'Bitte das Fenster offen lassen, bis die Werkstatt die Sitzung beendet …\n'
  # Wait until the location presses "Beenden" (state = ended) or removes the session, then clean up and say it is
  # safe to hand the Mac back. Nothing was installed; the only temporary files are removed on exit (trap above).
  j=0
  while [ $j -lt 450 ]; do
    REC="$(curl -fsS --max-time 20 "$API/$ID?token=$TOKEN" 2>/dev/null)" || break
    [ "$(jget "$REC" state)" = ended ] && break
    j=$((j+1)); sleep 4
  done
  printf '\nAbgeschlossen. Dieser Mac ist sauber – es wurde nichts installiert und alle temporären Dateien sind entfernt. Das Fenster kann geschlossen werden.\n'
else
  printf 'Hinweis: Das Ergebnis konnte nicht an die Werkstatt gesendet werden (Internetverbindung?).\n'
fi
