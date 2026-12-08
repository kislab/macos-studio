import AppKit
import SwiftUI
import StudioCore

/// Symbol in the menu bar: running tasks with progress and connected iPhones/iPads (also in DFU or
/// recovery mode) – visible even with the window closed. Can be switched off in Einstellungen.
struct MenuBarLabel: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var share = FirmwareShare.shared
    @ObservedObject var firmware = FirmwareStore.shared
    @ObservedObject var flasher = FlasherStore.shared
    @ObservedObject var monitor = DeviceMonitor.shared
    var body: some View {
        let busy = !model.activeTitle.isEmpty || firmware.downloading || flasher.running || MaintenanceStore.shared.working || share.installerTransfer != nil
        let special = monitor.usbDevices.contains { $0.mode == .dfu || $0.mode == .recovery }
        Image(systemName: busy ? "arrow.down.circle.fill" : !share.uploads.isEmpty ? "arrow.up.circle.fill" : special ? "bolt.horizontal.circle.fill" : "laptopcomputer.and.iphone")
    }
}

struct MenuBarContent: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var firmware = FirmwareStore.shared
    @ObservedObject var flasher = FlasherStore.shared
    @ObservedObject var monitor = DeviceMonitor.shared
    @ObservedObject var maintenance = MaintenanceStore.shared
    @ObservedObject var history = ActivityLog.shared
    @ObservedObject var share = FirmwareShare.shared
    @Environment(\.openWindow) private var openWindow

    private var dfu: Int { monitor.usbDevices.filter { $0.mode == .dfu }.count }
    private var recovery: Int { monitor.usbDevices.filter { $0.mode == .recovery }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 22, height: 22)
                Text(verbatim: "OS Studio").font(.headline)
                Spacer()
            }
            section(String(localized: "Vorgänge")) {
                let none = model.activeTitle.isEmpty && !firmware.downloading && !flasher.running && !maintenance.working
                    && share.installerTransfer == nil && share.uploads.isEmpty
                if !model.activeTitle.isEmpty {
                    task("externaldrive", model.activeTitle, model.status, progress: model.progress)
                }
                if let item = firmware.active, firmware.downloading {
                    task("arrow.down.circle", String(localized: "Firmware laden"), item.deviceNames.first ?? item.fileName, progress: firmware.progress)
                }
                if flasher.running {
                    task("bolt.fill", String(localized: "Flashen"), flasher.phase, progress: flasher.progress)
                }
                if let transfer = share.installerTransfer {
                    task("arrow.down.circle", String(localized: "Installer übernehmen"),
                         String(localized: "\(transfer.name.replacingOccurrences(of: ".app", with: "")) von „\(transfer.peer)“"),
                         progress: transfer.total > 0 ? min(100, Double(transfer.received) / Double(transfer.total) * 100) : nil)
                }
                ForEach(share.uploads) { upload in
                    task("arrow.up.circle", String(localized: "An „\(upload.client)“ senden"),
                         upload.name.replacingOccurrences(of: ".app", with: ""), progress: upload.percent)
                }
                if maintenance.working {
                    task("wrench.and.screwdriver", "MacTweaks", maintenance.status, progress: maintenance.progress.map { $0 * 100 })
                }
                if none { Text("Nichts läuft").font(.callout).foregroundStyle(.secondary) }
            }
            section(String(localized: "Geräte")) {
                ForEach(monitor.devices) { device in
                    row(device.productType.hasPrefix("iPad") ? "ipad" : "iphone", device.name == "iPhone/iPad" ? device.modelName : device.name,
                        badge: (String(localized: "Normal"), .green),
                        detail: device.details?.battery.map { String(localized: "Akku \($0) %") })
                }
                if dfu > 0 { row("bolt.horizontal.circle", String(localized: "iPhone oder iPad"), badge: ("DFU", .purple), detail: nil) }
                if recovery > 0 { row("laptopcomputer.and.iphone", String(localized: "iPhone oder iPad"), badge: (String(localized: "Wiederherstellung"), .orange), detail: nil) }
                if monitor.devices.isEmpty && dfu + recovery == 0 {
                    Text("Kein Gerät angeschlossen").font(.callout).foregroundStyle(.secondary)
                }
            }
            if !history.entries.isEmpty {
                section(String(localized: "Zuletzt")) {
                    ForEach(history.entries.prefix(3)) { entry in
                        row(ActivityLog.symbol(entry.kind), entry.title,
                            badge: entry.success ? (String(localized: "Erfolgreich"), .green) : (String(localized: "Fehlgeschlagen"), .red),
                            detail: entry.date.formatted(.relative(presentation: .named)))
                    }
                    Button("Ganzen Verlauf anzeigen") { model.section = "history"; showWindow() }
                        .buttonStyle(.link).font(.caption)
                }
            }
            Divider()
            HStack {
                Button("OS Studio öffnen") { showWindow() }.buttonStyle(.borderedProminent)
                Spacer()
                Button("Beenden") { NSApp.terminate(nil) }
            }
        }
        .padding(14).frame(width: 300)
        .onAppear { monitor.start(); if MainWindow.open == nil { MainWindow.open = openWindow } }
    }

    private func showWindow() {
        MainWindow.open = MainWindow.open ?? openWindow
        MainWindow.show()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }

    /// progress in percent (0–100); nil shows an indeterminate bar.
    private func task(_ symbol: String, _ title: String, _ detail: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                if let progress { Text(verbatim: "\(Int(progress.rounded())) %").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
            }
            if let progress { ProgressView(value: min(max(progress, 0), 100), total: 100) } else { ProgressView().progressViewStyle(.linear) }
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
    }

    private func row(_ symbol: String, _ title: String, badge: (String, Color), detail: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            StatusBadge(text: badge.0, color: badge.1)
        }
    }
}
