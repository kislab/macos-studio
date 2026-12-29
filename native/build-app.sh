#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash fetch-scanner.sh
swift build -c release --arch arm64 --arch x86_64 --product MacOSStudio
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
mkdir -p ../dist
APP="../dist/OS Studio.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/MacOSStudio" "$APP/Contents/MacOS/MacOSStudio"
for resource in "$BIN_DIR"/*.bundle; do
    [ ! -d "$resource" ] || ditto "$resource" "$APP/Contents/Resources/$(basename "$resource")"
done
# The native Checkup viewer (full-screen report shown on the customer's Mac) is built here and placed next to
# checkup.sh inside the resource bundle, so OS Studio can send it over the cable. It is NOT compiled on the customer Mac.
swift build -c release --arch arm64 --arch x86_64 --product CheckupViewer
CHECKUP_DIR="$APP/Contents/Resources/MacOSStudio_MacOSStudio.bundle/Contents/Resources/Checkup"
mkdir -p "$CHECKUP_DIR"
cp "$BIN_DIR/CheckupViewer" "$CHECKUP_DIR/viewer"
SPARKLE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/MacOSStudio"
cp ../docs/licenses/AppleDB.txt "$APP/Contents/Resources/AppleDB-LICENSE.txt"
cp ../docs/licenses/Sparkle.txt "$APP/Contents/Resources/Sparkle-LICENSE.txt"
cp ../docs/licenses/ClamAV.txt "$APP/Contents/Resources/ClamAV-LICENSE.txt"
cp ../assets/icons/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# German is the source language (texts are their own keys); English comes from Localization/en.lproj.
for lproj in Localization/*.lproj; do
    rm -rf "$APP/Contents/Resources/$(basename "$lproj")"
    ditto "$lproj" "$APP/Contents/Resources/$(basename "$lproj")"
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MacOSStudio</string>
<key>CFBundleIdentifier</key><string>com.appletools.macosstudio</string>
<key>CFBundleName</key><string>OS Studio</string>
<key>CFBundleDisplayName</key><string>OS Studio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.39.0</string>
<key>CFBundleVersion</key><string>130</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>de</string>
<key>CFBundleLocalizations</key><array><string>de</string><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>OS Studio benötigt Zugriff auf Wechselmedien, um mit Apples createinstallmedia einen bootfähigen USB-Stick zu erstellen.</string>
<key>NSLocalNetworkUsageDescription</key><string>OS Studio teilt geladene iPhone- und iPad-Firmware mit anderen Macs in deinem Netzwerk, damit jede Datei nur einmal von Apple geladen werden muss.</string>
<key>NSBonjourServices</key><array><string>_osstudio-fw._tcp</string></array>
<key>NSAppleEventsUsageDescription</key><string>OS Studio bittet den Finder, root-eigene Installer wiederherstellbar in den Papierkorb zu legen.</string>
<key>SUFeedURL</key><string>https://raw.githubusercontent.com/kislab/macos-studio/main/appcast.xml</string>
<key>SUPublicEDKey</key><string>xq0tRuG4Ddn5HYNr0SUqQ4eW4J7rtJhQq1P8BcAqfNs=</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUScheduledCheckInterval</key><integer>21600</integer>
<key>SUAutomaticallyUpdate</key><true/>
<key>SUAllowsAutomaticUpdates</key><true/>
<key>SUEnableSystemProfiling</key><false/>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireSignedFeed</key><true/>
</dict></plist>
PLIST
# Always the same self-signed certificate "OS Studio Signing" (login keychain of the release Mac), so macOS keeps
# privacy permissions (Accessibility, Automation) across updates. Without it: ad-hoc (permissions reset per build).
SIGN_ID="${OSSTUDIO_SIGN_ID:-OS Studio Signing}"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
  codesign --force --sign "$SIGN_ID" "$CHECKUP_DIR/viewer"        # so it runs at once on the customer Mac (incl. Apple Silicon)
  codesign --force --deep --sign "$SIGN_ID" "$APP"
  codesign -d -r- "$APP" 2>&1 | grep -q "certificate root" || { echo "Signatur ohne festes Zertifikat" >&2; exit 1; }
else
  echo "Hinweis: Zertifikat „$SIGN_ID“ fehlt – ad-hoc signiert (Freigaben gelten dann nur für diesen Build)." >&2
  codesign --force --sign - "$CHECKUP_DIR/viewer"
  codesign --force --deep --sign - "$APP"
fi
# Also place the signed universal viewer on its own in dist/, so it can be attached to the release as "checkup-viewer".
# checkup.sh downloads it from the latest release and shows it full-screen on the customer Mac.
cp "$CHECKUP_DIR/viewer" "../dist/checkup-viewer"
printf 'App erstellt: %s\n' "$APP"
printf 'Viewer erstellt: %s\n' "../dist/checkup-viewer"
