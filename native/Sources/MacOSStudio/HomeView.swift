import AppKit
import SwiftUI
import StudioCore

/// Places the home page and the sidebar can jump to.
enum Destination: Hashable {
    case home, download, local, findMac, usb, macHealth
    case device, firmware, flasher
    case modes, tweaks, chrome, workshop, history
    case settings
}

/// "Übersicht": this Mac, the connected iPhone/iPad, USB sticks and the running task at a glance, plus quick actions.
struct HomeView: View {
    @ObservedObject var model: StudioModel
    @ObservedObject private var chromeExtensions = ChromeExtensionStore.shared
    @ObservedObject var updates: AppUpdates
    @ObservedObject var monitor: DeviceMonitor
    let open: (Destination) -> Void

    private var thisMac: MacModel? {
        let id = HostSystem.hardwareModel
        return model.models.first { $0.identifiers.contains(id) }
    }
    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: String(localized: "Guten Morgen")
        case 11..<18: String(localized: "Hallo")
        default: String(localized: "Guten Abend")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(greeting).font(.system(size: 28, weight: .bold))
                    Text("Alles auf einen Blick – Mac, Geräte, USB und laufende Vorgänge.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 14)], spacing: 14) {
                    macTile
                    deviceTile
                    usbTile
                    taskTile
                }
                Text("Schnellaktionen").font(.headline).padding(.top, 4)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    action("externaldrive", String(localized: "USB-Installer erstellen"), String(localized: "Installer wählen, Stick wählen, fertig"), .usb)
                    action("arrow.down.circle", String(localized: "macOS laden"), recommendedText, .download)
                    action("bolt.fill", String(localized: "iPhone oder iPad flashen"), deviceActionText, .device)
                    action("wrench.and.screwdriver", "MacTweaks", String(localized: "Spotlight reparieren, Time-Machine-Backups löschen"), .tweaks)
                    if let ext = chromeExtensions.outdated.first {
                        action("puzzlepiece.extension", String(localized: "Chrome-Erweiterungen"),
                               String(localized: "Update verfügbar: \(ext.name) \(ext.version)"), .chrome,
                               highlight: !chromeExtensions.unseenUpdates.isEmpty)
                    } else {
                        action("puzzlepiece.extension", String(localized: "Chrome-Erweiterungen"), String(localized: "Basel Begleitschein, GSX Termine → Kalender"), .chrome)
                    }
                    action("laptopcomputer", String(localized: "Mac suchen"), String(localized: "Passende Installer für einen anderen Mac"), .findMac)
                }
                versionCard
            }
            .padding(.bottom, 8)
        }
        .onAppear { monitor.start() }
        .task { await model.scanDisks() }
    }

    // MARK: Tiles

    private var macTile: some View {
        let recommended = model.recommendedInstaller
        let current = recommended.map { HostSystem.relation(version: $0.version, build: $0.build) == .installed || !HostSystem.isNewer($0.version, than: HostSystem.version) } ?? true
        return tile("laptopcomputer", String(localized: "Dieser Mac"),
                    badge: model.installers.isEmpty ? nil : current ? (String(localized: "Aktuell"), .green) : (String(localized: "Update"), .blue),
                    title: thisMac?.name ?? HostSystem.hardwareModel,
                    detail: "macOS \(HostSystem.version) (\(HostSystem.build))") { open(current ? .findMac : .download) }
    }

    private var deviceTile: some View {
        let dfu = monitor.usbDevices.filter { $0.mode == .dfu }.count
        let recovery = monitor.usbDevices.filter { $0.mode == .recovery }.count
        let normal = monitor.devices.first
        let badge: (String, Color)? = dfu > 0 ? ("DFU", .purple) : recovery > 0 ? (String(localized: "Wiederherstellung"), .orange)
            : normal != nil ? (String(localized: "Normal"), .green) : nil
        let title: String = if let normal { normal.name.isEmpty ? normal.modelName : normal.name }
            else if dfu + recovery > 0 { String(localized: "iPhone oder iPad") }
            else { String(localized: "Kein Gerät") }
        let detail: String = if let normal { [normal.modelName, normal.version.isEmpty ? nil : "iOS \(normal.version)"].compactMap { $0 }.joined(separator: " · ") }
            else if dfu > 0 { String(localized: "Im DFU-Modus – bereit zum Flashen") }
            else if recovery > 0 { String(localized: "Im Wiederherstellungsmodus") }
            else { String(localized: "Per USB-Kabel anschließen") }
        return tile("iphone", String(localized: "Angeschlossen"), badge: badge, title: title, detail: detail) { open(.device) }
    }

    private var usbTile: some View {
        let disk = model.disks.first
        let count = model.disks.count
        return tile("externaldrive", String(localized: "USB-Sticks"),
                    badge: count > 0 ? (count == 1 ? String(localized: "1 Stick") : String(localized: "\(count) Sticks"), .secondary) : nil,
                    title: disk.map { "\($0.name) · \(String(format: "%.0f", $0.bytes / 1e9)) GB" } ?? String(localized: "Kein Stick"),
                    detail: disk != nil ? String(localized: "Bereit zum Erstellen") : String(localized: "USB-Stick anschließen")) { open(.usb) }
    }

    private var taskTile: some View {
        let running = !model.activeTitle.isEmpty
        let percent = model.progress.map { Int($0.rounded()) }
        return tile("arrow.down.circle", String(localized: "Vorgang"),
                    badge: running ? (String(localized: "Läuft"), .blue) : nil,
                    title: running ? model.activeTitle + (percent.map { " · \($0) %" } ?? "") : String(localized: "Nichts läuft"),
                    detail: running ? model.status : String(localized: "\(model.localItems.count) Installer auf diesem Mac"),
                    progress: running ? model.progress.map { $0 / 100 } : nil) { open(running ? .download : .local) }
    }

    private func tile(_ symbol: String, _ caption: String, badge: (String, Color)?, title: String, detail: String,
                      progress: Double? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    Text(caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if let badge { StatusBadge(text: badge.0, color: badge.1) }
                }
                Text(title).font(.headline).lineLimit(2).padding(.top, 4)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if let progress { ProgressView(value: progress).padding(.top, 2) }
                Spacer(minLength: 0)
            }
            .padding(16).frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator.opacity(0.5)))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
    }

    // MARK: Quick actions

    private var recommendedText: String {
        guard let item = model.recommendedInstaller else { return String(localized: "Offizielle Installer direkt von Apple") }
        return String(localized: "Empfohlen: \(item.title) \(item.version)")
    }
    private var deviceActionText: String {
        if monitor.usbDevices.contains(where: { $0.mode == .dfu }) { return String(localized: "Ein Gerät ist im DFU-Modus") }
        if monitor.usbDevices.contains(where: { $0.mode == .recovery }) { return String(localized: "Ein Gerät ist im Wiederherstellungsmodus") }
        return String(localized: "Neueste Firmware laden und installieren")
    }

    private func action(_ symbol: String, _ title: String, _ detail: String, _ target: Destination, highlight: Bool = false) -> some View {
        Button { open(target) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(highlight ? Color.orange : .secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if highlight { StatusBadge(text: String(localized: "Neu"), color: .orange) }
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator.opacity(0.5)))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
    }

    private var versionCard: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return HStack(spacing: 14) {
            Image(systemName: updates.availableVersion == nil ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 18)).foregroundStyle(updates.availableVersion == nil ? .green : .blue)
                .frame(width: 38, height: 38)
                .background((updates.availableVersion == nil ? Color.green : Color.blue).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                if let available = updates.availableVersion {
                    Text("OS Studio \(available) ist verfügbar").font(.headline)
                    Text("Du hast Version \(version).").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("OS Studio \(version) ist aktuell").font(.headline)
                    Text("Updates kommen automatisch, sobald eine neue Version erscheint.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if updates.availableVersion != nil {
                Button("Update öffnen …") { updates.check() }.buttonStyle(.borderedProminent).disabled(!updates.canCheck || model.busy)
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator.opacity(0.5)))
    }
}

/// Small colored capsule, e.g. "DFU", "Aktuell" or a count.
struct StatusBadge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2).background(color.opacity(0.15), in: Capsule())
            .lineLimit(1).fixedSize()
    }
}
