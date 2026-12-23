import AppKit
import SwiftUI
import StudioCore

enum AppSettings {
    static let showChangelogKey = "showChangelogAfterUpdate"
    static let otherMacsKey = "showCatalogOnlyInstallers"
    static let photosKey = "loadDevicePhotos"
    static let discoveryKey = "discoverNewDevices"
    static let signingKey = "checkFirmwareSigning"
    static let menuBarKey = "showMenuBarExtra"
    static let notifyKey = "notifyWhenDone"
    static let shareFirmwareKey = "shareFirmwareInNetwork"
    /// Days after which old rescued customer data is brought up; 0 = never.
    static let rescueReminderKey = "rescueReminderDays"
    /// Preferences "Alle Einstellungen zurücksetzen" removes. Update bookkeeping stays.
    static let resettable = ["selectedTargetMac", "macCategoryFilter", "macYearFilter", "firmwareFolder",
                             showChangelogKey, otherMacsKey, photosKey, discoveryKey, signingKey, menuBarKey, notifyKey, shareFirmwareKey, rescueReminderKey]
}

@MainActor final class SettingsState: ObservableObject {
    @Published var confirmReset = false
    @Published var notice: String?
    @Published var category = 0
}

struct SettingsView: View {
    @ObservedObject var updates: AppUpdates
    @ObservedObject var model: StudioModel
    @ObservedObject var firmware: FirmwareStore
    @ObservedObject private var share = FirmwareShare.shared
    @ObservedObject var photos: DevicePhotoStore
    @ObservedObject var discovery: DeviceDiscoveryStore
    @StateObject private var state = SettingsState()
    @AppStorage(AppSettings.menuBarKey) private var showMenuBar = true
    @AppStorage(AppSettings.notifyKey) private var notify = true
    @State private var notificationsDenied = false

    private var showChangelog: Binding<Bool> {
        Binding(get: { UserDefaults.standard.object(forKey: AppSettings.showChangelogKey) as? Bool ?? true },
                set: { UserDefaults.standard.set($0, forKey: AppSettings.showChangelogKey); state.objectWillChange.send() })
    }
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "–") (Build \(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    /// Small card next to the version box: opens the website.
    private var websiteBox: some View {
        Link(destination: AppLinks.website) {
            HStack(spacing: 10) {
                Image(systemName: "globe").font(.title3).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Die Website").font(.headline).foregroundStyle(.primary)
                    Text(verbatim: "osstudio.shop").font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).card(radius: 10)
        }
        .buttonStyle(.plain)
        .help("Website mit Download, Anleitung und „Was ist neu“ öffnen")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: String(localized: "Einstellungen"), subtitle: String(localized: "Kleine Dinge nach deinem Geschmack. Alles wird sofort gespeichert."))
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(categories.indices, id: \.self) { index in
                        categoryRow(index)
                    }
                    Spacer(minLength: 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "OS Studio").font(.headline)
                        Text(version).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).card(radius: 10)
                }
                .frame(width: 220)
                VStack(alignment: .leading, spacing: 16) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            CardTitle(categories[state.category].0, symbol: categories[state.category].1, color: categoryColors[state.category])
                                .font(.title3)
                            Divider()
                            selectedSection
                        }
                        .task(id: notify) { notificationsDenied = await Notifier.shared.authorization() == .denied }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                    }
                    websiteBox
                }
            }
        }
        .confirmationDialog("Alle Einstellungen zurücksetzen?", isPresented: $state.confirmReset, titleVisibility: .visible) {
            Button("Zurücksetzen", role: .destructive) { reset() }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Geladene Installer, Firmware-Dateien und USB-Sticks bleiben unverändert.") }
        .alert("Hinweis", isPresented: Binding(get: { state.notice != nil }, set: { if !$0 { state.notice = nil } })) {
            Button("OK") { state.notice = nil }
        } message: { Text(state.notice ?? "") }
    }

    private func reset() {
        AppSettings.resettable.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        updates.automaticChecks = true
        updates.automaticInstall = true
        model.showOtherMacInstallers = true
        model.selectedMac = ""
        firmware.resetFolder()
        if !photos.enabled { photos.enabled = true }
        if !firmware.checkSigning { firmware.checkSigning = true }
        if !share.enabled { share.enabled = true }
        UserDefaults.standard.removeObject(forKey: "selectedTargetMac")
        state.notice = String(localized: "Alle Einstellungen wurden zurückgesetzt.")
    }

    private var categories: [(String, String)] {
        [(String(localized: "Allgemein"), "gearshape"),
         (String(localized: "macOS-Installer"), "arrow.down.circle"),
         (String(localized: "iPhone & iPad"), "iphone"),
         (String(localized: "Neue Geräte"), "sparkle.magnifyingglass"),
         (String(localized: "Diagnose & Hilfe"), "stethoscope"),
         (String(localized: "Zurücksetzen"), "arrow.counterclockwise")]
    }
    private let categoryColors: [Color] = [.blue, .orange, .indigo, .teal, .gray, .red]

    private func categoryRow(_ index: Int) -> some View {
        let on = state.category == index
        return Button { state.category = index } label: {
            HStack(spacing: 10) {
                IconTile(symbol: categories[index].1, color: on ? .white : categoryColors[index], size: 26)
                    .background(on ? categoryColors[index] : .clear, in: RoundedRectangle(cornerRadius: 7))
                Text(categories[index].0).fontWeight(on ? .semibold : .regular)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(on ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var selectedSection: some View {
        switch state.category {
        case 0: updatesSection
        case 1: installerSection
        case 2: deviceSection
        case 3: discoverySection
        case 4: diagnosisSection
        default: resetSection
        }
    }

    @ViewBuilder private var updatesSection: some View {
        Toggle("Symbol in der Menüleiste anzeigen", isOn: $showMenuBar)
        Text("Zeigt laufende Vorgänge mit Fortschritt und angeschlossene Geräte – auch im DFU- oder Wiederherstellungsmodus. Mit Symbol läuft OS Studio nach dem Schließen des Fensters in der Menüleiste weiter.")
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        Toggle("Mitteilung, wenn ein Vorgang fertig ist", isOn: $notify)
        Text("macOS meldet sich, wenn ein Download, USB-Stick, Flashen oder MacTweaks fertig ist oder fehlschlägt – nur wenn das Fenster von OS Studio gerade nicht vorne ist.")
            .font(.caption).foregroundStyle(.secondary)
        if notify && notificationsDenied {
            HStack(spacing: 8) {
                Label("Mitteilungen sind für OS Studio in den Systemeinstellungen ausgeschaltet.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                Button("Systemeinstellungen öffnen") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }.controlSize(.small)
            }
        }
        Divider()
        Toggle("Automatisch nach Updates suchen", isOn: Binding(get: { updates.automaticChecks }, set: { updates.automaticChecks = $0 }))
        Toggle("Updates automatisch installieren", isOn: Binding(get: { updates.automaticInstall }, set: { updates.automaticInstall = $0 }))
            .disabled(!updates.automaticChecks)
        Text("Neue Versionen werden schon im Startbildschirm geladen, geprüft und installiert – oder im Hintergrund, sobald kein Vorgang läuft. OS Studio startet danach kurz neu.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Neuigkeiten nach einem Update anzeigen", isOn: showChangelog)
        HStack {
            Text("Installierte Version: \(version)").foregroundStyle(.secondary)
            Spacer()
            Link("Was ist neu", destination: AppLinks.whatsNew)
            Link("Website", destination: AppLinks.website)
            Button("Jetzt nach Updates suchen") { updates.check() }.disabled(!updates.canCheck || model.busy)
        }
    }

    @ViewBuilder private var installerSection: some View {
        Toggle("Installer für andere Macs anzeigen", isOn: $model.showOtherMacInstallers)
        Text("Zeigt auch macOS-Versionen, die dieser Mac selbst nicht installieren kann – z. B. für USB-Sticks anderer Macs.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var deviceSection: some View {
        HStack {
            Text("Speicherort für Firmware").fontWeight(.medium)
            Spacer()
            Text(firmware.usesDownloads ? "Downloads" : firmware.folder.path)
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button("Ändern …") { firmware.chooseFolder() }.disabled(firmware.downloading)
            if !firmware.usesDownloads { Button("Downloads verwenden") { firmware.resetFolder() }.disabled(firmware.downloading) }
        }
        Toggle("Firmware und Installer im Netzwerk teilen", isOn: $share.enabled)
        Text("Andere Macs mit OS Studio im selben Netzwerk können geladene Firmware und fertige macOS-Installer von diesem Mac holen – und umgekehrt. So wird jede Datei nur einmal von Apple geladen. Geteilt werden nur IPSW-Dateien aus dem Firmware-Ordner und Installer unter „Installer lokal“, nur zum Lesen. Jede Firmware wird mit Apples Prüfsumme geprüft, jeder Installer mit Apples Signatur.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Signatur-Status der Firmware anzeigen", isOn: $firmware.checkSigning)
        Text("Zeigt bei jeder Firmware, ob Apple sie noch signiert. Die Angabe kommt von ipsw.me; dabei wird nur die iOS-Versionsnummer abgefragt.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Gerätefotos von Apple laden", isOn: $photos.enabled)
        HStack {
            Text("Fotos werden beim Start von Apples Support-Seiten geladen und auf diesem Mac zwischengespeichert (\(ByteCountFormatter.string(fromByteCount: photos.cacheBytes, countStyle: .file))).")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Zwischenspeicher leeren") { photos.clearCache(); state.notice = String(localized: "Gerätefotos gelöscht.") + (photos.enabled ? String(localized: " Sie werden neu von Apple geladen.") : "") }
        }
    }

    @ViewBuilder private var discoverySection: some View {
        Toggle("Neue iPhones, iPads und Macs automatisch erkennen", isOn: $discovery.enabled)
        Text("Gleicht einmal täglich Apples Geräte- und macOS-Listen mit der eingebauten Datenbank ab. Nur für unbekannte Modellkennungen werden Name und Daten bei AppleDB (appledb.dev) nachgeschlagen; es werden keine Daten über diesen Mac gesendet.")
            .font(.caption).foregroundStyle(.secondary)
        Text("Damit die Installer-Liste zeigt, für welche Macs ein Build ist, lädt die App außerdem höchstens einmal pro Woche AppleDBs allgemeine Geräteliste.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Group {
                if discovery.running { Text("Wird geprüft …") }
                else if let error = discovery.lastError { Text(error) }
                else if let date = discovery.lastChecked {
                    Text("Zuletzt geprüft: \(date.formatted(date: .abbreviated, time: .shortened)) · \(discovery.discoveredNames.count) automatisch erkannt")
                } else { Text("Noch nicht geprüft") }
            }.font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Jetzt prüfen") { Task { await model.refreshDevices(force: true) } }
                .disabled(!discovery.enabled || discovery.running)
        }
        if !discovery.discoveredNames.isEmpty {
            Text(discovery.discoveredNames.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    @ViewBuilder private var diagnosisSection: some View {
        HStack {
            Text("Fehlerbericht mit App-Infos und dem letzten Protokoll als Textdatei sichern.").foregroundStyle(.secondary)
            Spacer()
            Button("Diagnose exportieren …") { model.exportDiagnostics() }
        }
    }

    @ViewBuilder private var resetSection: some View {
        HStack {
            Text("Ziel-Mac, Filter, Speicherort und alle Schalter auf Standard setzen.").foregroundStyle(.secondary)
            Spacer()
            Button("Alle Einstellungen zurücksetzen", role: .destructive) { state.confirmReset = true }
        }
    }
}

/// Project website (GitHub Pages); "Was ist neu" fills itself from CHANGELOG.md.
enum AppLinks {
    static let website = URL(string: "https://osstudio.shop/")!
    static let whatsNew = URL(string: "https://osstudio.shop/neu.html")!
}
