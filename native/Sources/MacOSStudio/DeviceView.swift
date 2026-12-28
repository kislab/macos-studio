import AppKit
import SwiftUI
import StudioCore

/// "Gerät": everything for the iPhone/iPad that is plugged in right now – in normal, recovery or DFU mode.
/// The app recognises the model and shows the newest firmware Apple signs for it. Two explicit steps:
/// "Firmware laden" (download only), then "Flashen …" (button + confirmation). Nothing starts by itself.
/// "Reparieren" (Apple Configurator's Revive) keeps the data.
struct DeviceView: View {
    @ObservedObject var store: FlasherStore
    @ObservedObject var firmware: FirmwareStore
    @ObservedObject var studio: StudioModel
    @ObservedObject var photos: DevicePhotoStore
    @ObservedObject var monitor = DeviceMonitor.shared
    @State private var reportDevice: FlashDevice?
    @State private var labelDevice: FlashDevice?
    @State private var confirmRecovery: DeviceMonitor.Device?
    /// Mac: cfgutil downloads and installs the newest macOS itself (no local IPSW catalog).
    @State private var confirmMacRestore: FlashDevice?
    /// ECID of the device shown on the right.
    @State private var picked: String?
    private var current: FlashDevice? { store.devices.first { $0.ecid == picked } ?? store.devices.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.tool == nil { configuratorMissing } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let device = current {
                            HStack(alignment: .top, spacing: 16) {
                                deviceList(selected: device).frame(width: 236)
                                detail(device).frame(maxWidth: .infinity)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            devicesCard
                            jobCards
                        }
                        // Switched on under "DFU & Wiederherstellung"; shown here only while it is active.
                        if monitor.auto != .off { AutoRecoveryPanel(monitor: monitor, disabled: store.running || store.pendingFlash != nil) }
                    }
                }
            }
        }
        .onChange(of: monitor.auto) { state in if case .done = state { Task { try? await Task.sleep(nanoseconds: 4_000_000_000); await store.refresh() } } }
        .onChange(of: monitor.usbDevices) { _ in Task { await store.refresh() } }   // plugged in / mode changed → list at once
        .onChange(of: store.devices) { devices in
            if !devices.contains(where: { $0.ecid == picked }), !store.running { picked = devices.first?.ecid }
        }
        .task {
            monitor.start()
            if firmware.items.isEmpty { await firmware.load() }
            await store.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !store.running { await store.refresh() }
            }
        }
        .confirmationDialog(FindMyCheck.title(store.confirmFlash.map { monitor.findMy($0.device) } ?? nil, isMac: store.confirmFlash.map { DeviceDiscovery.isMac($0.device.productType) } ?? false),
                            isPresented: Binding(get: { store.confirmFlash != nil }, set: { if !$0 { store.confirmFlash = nil } }), titleVisibility: .visible) {
            if let pick = store.confirmFlash {
                let findMy = monitor.findMy(pick.device)
                Button(findMy == true ? String(localized: "Trotzdem löschen und flashen") : String(localized: "Löschen und \(pick.item.platform) \(pick.item.version) installieren"), role: .destructive) {
                    store.lastWasRepair = true
                    store.historyNote = FindMyCheck.historyNote(findMy)
                    Task { await store.flashDownloaded(pick.device, pick.item, firmware: firmware, studio: studio) }
                    store.confirmFlash = nil
                }
            }
            Button("Abbrechen", role: .cancel) { store.confirmFlash = nil }
        } message: {
            if let pick = store.confirmFlash {
                Text(verbatim: String(localized: "\(pick.device.modelName) (ECID \(pick.device.ecid)) wird vollständig gelöscht und mit \(pick.item.platform) \(pick.item.version) (\(pick.item.build)) neu installiert. Kabel nicht trennen.")
                     + "\n\n" + FindMyCheck.message(monitor.findMy(pick.device), isMac: DeviceDiscovery.isMac(pick.device.productType)))
            }
        }
        .sheet(item: $reportDevice) { device in
            ReportJobSheet(title: String(localized: "Geräte-Bericht erstellen"), subject: device.modelName,
                           job: ReportJob.remembered[device.ecid] ?? ReportJob()) { job in
                ReportJob.remembered[device.ecid] = job
                DeviceReport.save(device: device, known: monitor.lastKnown(ecid: device.ecid), photo: photos.image(for: device.productType), job: job)
            }
        }
        .sheet(item: $labelDevice) { device in
            let job = ReportJob.remembered[device.ecid] ?? ReportJob()
            LabelSheet(subject: device.modelName,
                       info: LabelInfo(job: job, model: device.modelName, serial: monitor.lastKnown(ecid: device.ecid)?.details?.serial,
                                       extra: "ECID \(device.ecid)")) { info in
                ReportJob.remembered[device.ecid] = info.updating(job)
                info.record()
            }
        }
        .confirmationDialog("Wiederherstellungsmodus starten?", isPresented: Binding(get: { confirmRecovery != nil }, set: { if !$0 { confirmRecovery = nil } }), titleVisibility: .visible) {
            Button("Wiederherstellungsmodus starten") {
                if let device = confirmRecovery { Task { await monitor.enterRecovery(device) } }
                confirmRecovery = nil
            }
            Button("Abbrechen", role: .cancel) { confirmRecovery = nil }
        } message: {
            Text("„\(confirmRecovery?.name ?? "")“ startet neu und zeigt Laptop und Kabel. Dabei wird nichts gelöscht – erst eine Wiederherstellung im Finder würde das Gerät löschen. Mit „Normal starten“ kommt es wieder heraus.")
        }
        .alert("Hinweis", isPresented: Binding(get: { monitor.message != nil }, set: { if !$0 { monitor.message = nil } })) {
            Button("OK") { monitor.message = nil }
        } message: { Text(monitor.message ?? "") }
        .confirmationDialog(FindMyCheck.macTitle, isPresented: Binding(get: { confirmMacRestore != nil }, set: { if !$0 { confirmMacRestore = nil } }), titleVisibility: .visible) {
            if let device = confirmMacRestore {
                Button("Mac löschen und neueste macOS installieren", role: .destructive) {
                    store.lastWasRepair = true
                    Task { await store.repair(device, .restoreLatest, studio: studio) }
                    confirmMacRestore = nil
                }
            }
            Button("Abbrechen", role: .cancel) { confirmMacRestore = nil }
        } message: {
            if let device = confirmMacRestore {
                Text(verbatim: String(localized: "\(device.modelName) (ECID \(device.ecid)) wird vollständig gelöscht. Die neueste von Apple signierte macOS-Version wird geladen und neu installiert. Kabel nicht trennen.")
                     + "\n\n" + FindMyCheck.macMessage)
            }
        }
        .confirmationDialog("Gerät reparieren?", isPresented: Binding(get: { store.confirmRevive != nil }, set: { if !$0 { store.confirmRevive = nil } }), titleVisibility: .visible) {
            Button("Reparieren – Daten bleiben erhalten") {
                if let device = store.confirmRevive { Task { await store.repair(device, .revive, studio: studio) } }
                store.confirmRevive = nil
            }
            Button("Abbrechen", role: .cancel) { store.confirmRevive = nil }
        } message: {
            Text("\(store.confirmRevive?.modelName ?? "Gerät") bekommt sein System neu installiert. Fotos, Apps und Daten bleiben erhalten. Dauert einige Minuten; Kabel nicht trennen.")
        }
        .confirmationDialog("Vorgang abbrechen?", isPresented: $store.confirmCancel, titleVisibility: .visible) {
            Button("Abbrechen erzwingen", role: .destructive) { store.cancel() }
            Button("Weiter", role: .cancel) {}
        } message: { Text("Ein Abbruch kann das Gerät im Wiederherstellungsmodus zurücklassen. Danach einfach erneut starten.") }
        .alert("Hinweis", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    // MARK: Devices

    /// `recoveryOrDFU`: cfgutil lists the device without UDID, but no USB device could be assigned to it.
    private enum Mode { case recovery, dfu, normal, restoring, recoveryOrDFU }
    private func mode(of device: FlashDevice) -> Mode {
        let entries = monitor.usbDevices.map { DeviceModeMatch.USBEntry(mode: $0.mode, ecid: $0.ecid, locationID: $0.locationID) }
        switch DeviceModeMatch.usbMode(for: device, among: entries, others: store.devices) {
        case .dfu: return .dfu
        case .recovery: return .recovery
        // Normal USB ID but no UDID: the restore system is running (or a failed restore got stuck there).
        case .normal: return device.udid == nil ? .restoring : .normal
        case nil: return device.udid == nil ? .recoveryOrDFU : .normal   // cfgutil has no UDID for recovery/DFU devices
        }
    }
    /// Newest firmware Apple signs for this model (the catalog keeps only current versions, newest first).
    private func newest(for device: FlashDevice) -> Firmware? {
        device.productType.isEmpty ? nil : firmware.items.first { $0.devices.contains(device.productType) }
    }
    /// Devices in DFU/recovery on USB that cfgutil has not listed yet.
    private var pendingUSB: Int {
        let onUSB = monitor.usbDevices.filter { $0.mode != .normal }
        let known = onUSB.filter { usb in usb.ecid != nil }
        let waiting = known.filter { usb in !store.devices.contains { device in usb.ecid.map { CfgUtil.sameECID(cfgutil: device.ecid, usbHex: $0) } ?? false } }
        // Without a readable ECID: compare counts with the devices cfgutil lists without UDID.
        let unknown = onUSB.count - known.count
        let unlisted = max(0, unknown - store.devices.filter { $0.udid == nil }.count)
        return waiting.count + unlisted
    }
    /// The USB device belonging to `device` (for the hub warning).
    private func usb(for device: FlashDevice) -> DeviceMonitor.USBDevice? {
        monitor.usbDevices.first { $0.ecid.map { CfgUtil.sameECID(cfgutil: device.ecid, usbHex: $0) } ?? false }
            ?? monitor.usbDevices.first { $0.ecid == nil && $0.locationID != nil && $0.locationID == device.locationID }
    }

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(String(localized: "Angeschlossene Geräte"), symbol: "cable.connector")
            if pendingUSB > 0 { pendingLabel } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Warte auf ein iPhone, iPad oder Mac (Apple Silicon) – per USB anstecken, gern direkt im DFU- oder Wiederherstellungsmodus.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
    private var pendingLabel: some View {
        Label("Gerät im DFU- oder Wiederherstellungsmodus erkannt – Modell wird gelesen …", systemImage: "hourglass")
            .font(.callout).foregroundStyle(.secondary)
    }

    /// Left column: every connected device, the selected one highlighted.
    private func deviceList(selected: FlashDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(store.devices.count) angeschlossen").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 6)
            ForEach(store.devices) { device in
                Button { picked = device.ecid } label: { listRow(device, on: device.ecid == selected.ecid) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(device.ecid == selected.ecid ? .isSelected : [])
            }
            if pendingUSB > 0 { pendingLabel.padding(10) }
            Spacer(minLength: 12)
            Label("Weiteres Gerät einfach anstecken", systemImage: "cable.connector")
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func listRow(_ device: FlashDevice, on: Bool) -> some View {
        let active = isActive(device)
        return HStack(spacing: 12) {
            photo(device, width: 44, height: 54, corner: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: device.name.isEmpty ? device.modelName : device.name).font(.headline).lineLimit(1)
                Text(verbatim: listStatus(device, active: active)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if active {
                    StudioBar(value: (store.running ? store.progress : firmware.progress).map { $0 / 100 }, height: 7)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(on ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.accentColor.opacity(0.6) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    private func isActive(_ device: FlashDevice) -> Bool { store.activeECID == device.ecid || store.pendingFlash == device.ecid }
    private func listStatus(_ device: FlashDevice, active: Bool) -> String {
        if active {
            let text = store.running ? String(localized: "Wird bearbeitet …") : String(localized: "Firmware wird geladen")
            return text + ((store.running ? store.progress : firmware.progress).map { " \(Int($0.rounded())) %" } ?? "")
        }
        switch mode(of: device) {
        case .restoring: return String(localized: "Hängt fest – neu flashen")
        case .recovery, .dfu, .recoveryOrDFU: return String(localized: "Bereit zum Reparieren")
        case .normal:
            guard let details = info(device)?.details else { return String(localized: "Bitte entsperren") }
            return [details.battery.map { "\($0) %" },
                    details.freeBytes.map { String(localized: "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) frei") }]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }
    private func info(_ device: FlashDevice) -> DeviceMonitor.Device? { monitor.devices.first { $0.id == device.udid } }

    /// Running or finished job; with several devices only next to the one it belongs to.
    @ViewBuilder private var jobCards: some View {
        if firmware.downloading, store.pendingFlash != nil { downloadCard }
        if store.running || (store.result != nil && store.lastWasRepair) {
            FlashProgressCard(store: store, title: String(localized: "Fortschritt"))
        }
    }

    private func detail(_ device: FlashDevice) -> some View {
        let mode = mode(of: device)
        let item = newest(for: device)
        let downloaded = item.flatMap { firmware.existing($0) } != nil
        let idle = !store.running && store.pendingFlash == nil && !firmware.downloading && !studio.busy && !studio.loading
        return VStack(alignment: .leading, spacing: 14) {
            deviceHero(device)
            if isActive(device) || !store.devices.contains(where: isActive) { jobCards }
            if mode == .normal, let info = info(device) { infoCard(info) }
            if DeviceDiscovery.isMac(device.productType) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.trianglebadge.exclamationmark").font(.title2).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: FindMyCheck.macTitle).font(.headline)
                        Text(verbatim: FindMyCheck.macMessage).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack(alignment: .top, spacing: 14) {
                repairCard(device, mode: mode, idle: idle)
                if DeviceDiscovery.isMac(device.productType) {
                    macFlashCard(device, mode: mode, idle: idle)
                } else {
                    flashCard(device, item: item, downloaded: downloaded, idle: idle)
                }
            }
            if usb(for: device)?.viaHub == true {
                Label("Über Hub/Dock angeschlossen. Flashen klappt, kann aber länger dauern: Die App wartet länger auf das Gerät und versucht es bei Verbindungsabbruch automatisch bis zu dreimal. Klappt es dann nicht, direkt am Mac anschließen.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if mode == .restoring && !store.running {
                Label("Steckt im Wiederherstellungs-System fest (z. B. nach einem Abbruch). Gerät in den DFU-Modus bringen (Extras) – am besten direkt am Mac – und erneut flashen.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    /// Battery, storage and Find My of a trusted device in normal mode.
    @ViewBuilder private func infoCard(_ info: DeviceMonitor.Device) -> some View {
        if let details = info.details {
            HStack(spacing: 10) {
                if let battery = details.battery {
                    fact("battery.75percent", String(localized: "Akku"), "\(battery) %" + (details.charging == true ? " · " + String(localized: "lädt") : ""),
                         color: battery <= 20 ? .red : .green, progress: Double(battery) / 100)
                }
                if let total = details.totalBytes, total > 0 {
                    let free = details.freeBytes ?? 0
                    fact("internaldrive", String(localized: "Speicher"),
                         String(localized: "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) frei von \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"),
                         color: .indigo, progress: Double(total - free) / Double(total))
                }
                if let findMy = details.findMy {
                    fact("location.fill", String(localized: "„Wo ist?“"), findMy ? String(localized: "An") : String(localized: "Aus"),
                         color: findMy ? .orange : .green,
                         help: findMy ? String(localized: "Nach dem Flashen fragt das Gerät nach der Apple-ID des Besitzers (Aktivierungssperre).")
                                      : String(localized: "Keine Aktivierungssperre nach dem Flashen."))
                }
                if let activation = details.activation, activation != "Activated" {
                    fact("lock.open", String(localized: "Aktivierung"), activation == "Unactivated" ? String(localized: "Nicht aktiviert") : activation, color: .orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Label("Gerät entsperren und auf „Vertrauen“ tippen – dann erscheinen hier Akku, Speicher, Seriennummer und „Wo ist?“.", systemImage: "lock.iphone")
                .font(.callout).foregroundStyle(.secondary)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    private func fact(_ symbol: String, _ title: String, _ value: String, color: Color, progress: Double? = nil, help: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                if let progress { StudioBar(value: progress, color: color, height: 6) }
            }
        }
        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .help(help ?? "")
    }

    /// Big device card: photo, name, system version and serial number. The mode is not shown – it is visible on the device.
    private func deviceHero(_ device: FlashDevice) -> some View {
        let known = info(device) ?? monitor.lastKnown(ecid: device.ecid)
        let system = known.flatMap { known -> String? in
            guard !known.version.isEmpty else { return nil }
            return [known.productType.hasPrefix("iPad") ? "iPadOS" : "iOS", known.version, known.details?.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }
        let main = [device.name.isEmpty ? nil : device.modelName, system, known?.details?.serial.map { String(localized: "Seriennummer \($0)") }].compactMap { $0 }
        return HStack(spacing: 20) {
            photo(device, width: 92, height: 116, corner: 14)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Text(verbatim: device.name.isEmpty ? device.modelName : device.name).font(.title2.bold()).lineLimit(1)
                    if isActive(device) { ProgressView().controlSize(.small) }
                }
                if !main.isEmpty { Text(verbatim: main.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                Text(verbatim: [device.productType.isEmpty ? nil : device.productType, "ECID \(device.ecid)",
                                usb(for: device)?.viaHub == true ? String(localized: "über Hub") : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 8) {
                    Button { reportDevice = device } label: { Label("Bericht (PDF) …", systemImage: "doc.richtext") }
                        .help("Geräte-Bericht für Kunden: Modell, Seriennummer, Akku, „Wo ist?“ und durchgeführte Arbeiten – mit Platz für Unterschriften")
                    Button { labelDevice = device } label: { Label("Etikett …", systemImage: "qrcode") }
                        .help("Kleines Etikett mit Kunde, Auftrag, Modell, Seriennummer und QR-Code für Gerät oder Kiste drucken")
                }.padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RadialGradient(colors: [Color.accentColor.opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 380),
                    in: RoundedRectangle(cornerRadius: 14))
        .card()
    }

    @ViewBuilder private func photo(_ device: FlashDevice, width: CGFloat, height: CGFloat, corner: CGFloat) -> some View {
        if let photo = photos.image(for: device.productType) {
            Image(nsImage: photo).resizable().interpolation(.high).scaledToFit().padding(width * 0.07)
                .frame(width: width, height: height).background(.white, in: RoundedRectangle(cornerRadius: corner))
        } else {
            Image(systemName: device.productType.hasPrefix("iPad") ? "ipad" : "iphone").font(.system(size: width * 0.5, weight: .light))
                .foregroundStyle(.secondary).frame(width: width, height: height)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: corner))
        }
    }

    /// Apple Configurator's "Revive": reinstalls the system and keeps photos, apps and data. Only possible in
    /// recovery or DFU mode; in normal mode the card says how to get there.
    private func repairCard(_ device: FlashDevice, mode: Mode, idle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(symbol: "wrench.and.screwdriver", color: .green, size: 40)
                Text("Reparieren").font(.headline)
                StatusBadge(text: String(localized: "Daten bleiben"), color: .green)
            }
            Text("System neu installieren. Immer zuerst versuchen – Flashen löscht dagegen alles.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if mode == .normal {
                Text("Geht erst im Wiederherstellungsmodus.").font(.caption).foregroundStyle(.secondary)
                Button("Modus wechseln …", systemImage: "arrow.uturn.down") { confirmRecovery = info(device) }
                    .controlSize(.large).disabled(info(device) == nil || monitor.working || !idle)
                    .help("Startet das Gerät nach Rückfrage im Wiederherstellungsmodus neu. Es wird nichts gelöscht.")
            } else {
                Button("Reparieren", systemImage: "wrench.and.screwdriver") { store.confirmRevive = device }
                    .buttonStyle(.borderedProminent).tint(.green).controlSize(.large).disabled(!idle)
                    .help("System neu installieren, Daten bleiben erhalten (Apple: „Revive“)")
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(tint: mode == .normal ? nil : .green)
    }

    /// Erase and install the newest signed firmware: first "Firmware laden", then "Löschen und flashen …".
    private func flashCard(_ device: FlashDevice, item: Firmware?, downloaded: Bool, idle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(symbol: "bolt.fill", color: .red, size: 40)
                Text("Neu flashen").font(.headline)
                StatusBadge(text: String(localized: "löscht alles"), color: .red)
            }
            if let item {
                HStack(spacing: 8) {
                    Text("\(item.platform) \(item.version) (\(item.build))").font(.callout.weight(.medium))
                    SigningBadge(signed: firmware.signed(item))
                }
                Label(downloaded ? String(localized: "Geladen und bereit") : String(localized: "Noch nicht geladen – zuerst „Firmware laden“"),
                      systemImage: downloaded ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.caption).foregroundStyle(downloaded ? .green : .secondary)
                if let file = firmware.existing(item) { IPSWLocation(file: file) }
            } else if firmware.loading {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Apple-Firmwareliste wird geladen …") }.font(.callout).foregroundStyle(.secondary)
            } else if firmware.items.isEmpty {
                HStack { Text("Apple-Firmwareliste nicht geladen.").foregroundStyle(.secondary); Button("Erneut laden") { Task { await firmware.load() } } }.font(.callout)
            } else {
                Text(device.productType.isEmpty ? String(localized: "Modell unbekannt – Gerät kurz ab- und wieder anstecken.") : String(localized: "Keine aktuelle Firmware für \(device.productType) bei Apple gefunden."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { flashButtons(device, item: item, downloaded: downloaded, idle: idle) }
                VStack(alignment: .leading, spacing: 8) { flashButtons(device, item: item, downloaded: downloaded, idle: idle) }
            }
            if item != nil {
                Divider().padding(.vertical, 2)
                Toggle(isOn: $store.autoFlashAfterDownload) { Text("Nach dem Laden automatisch flashen") }
                    .toggleStyle(.switch).controlSize(.small).font(.callout)
                    .help("Wenn an: Nach „Firmware laden“ wird ohne weiteren Klick gelöscht und installiert. Bei aktivem „Wo ist?“ wird trotzdem nachgefragt.")
                if store.autoFlashAfterDownload {
                    Label("Löscht und installiert direkt nach dem Download – ohne weitere Rückfrage.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    /// Apple Silicon Macs: there is no local IPSW catalog – cfgutil loads and installs the newest signed
    /// macOS itself (Apple "Restore"). Only in DFU mode; erases the Mac. "Reparieren" (data kept) is in the
    /// card next to it and works the same as for iPhone/iPad.
    private func macFlashCard(_ device: FlashDevice, mode: Mode, idle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(symbol: "bolt.fill", color: .red, size: 40)
                Text("Neu flashen").font(.headline)
                StatusBadge(text: String(localized: "löscht alles"), color: .red)
            }
            Text("Lädt die neueste von Apple signierte macOS-Version und installiert sie neu. Der Mac muss im DFU-Modus sein; eine Internetverbindung ist nötig.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if mode == .normal {
                Text("Nur im DFU-Modus möglich – Anleitung unter „Extras“.").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Neueste macOS installieren …", systemImage: "bolt.fill") { confirmMacRestore = device }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(!idle)
                    .help("Löscht den Mac und installiert die neueste macOS-Version (Apple „Restore“) – nach Rückfrage")
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    @ViewBuilder private func flashButtons(_ device: FlashDevice, item: Firmware?, downloaded: Bool, idle: Bool) -> some View {
        if downloaded {
            Button("Löschen und flashen …", systemImage: "bolt.fill") { if let item { store.confirmFlash = (device, item) } }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(!idle)
                .help("Löscht das Gerät und installiert die geladene Firmware – nach Rückfrage")
        } else {
            Button("Firmware laden", systemImage: "arrow.down.circle") {
                if let item { Task { await store.download(for: device, item, firmware: firmware, studio: studio) } }
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(item == nil || !idle)
            .help("Lädt nur die Firmware und prüft sie – am Gerät wird nichts verändert")
        }
        Button("Andere Version …") { store.selected = device.ecid; firmware.section = .flasher }
            .disabled(!idle).help("Eine bestimmte IPSW-Datei im Flasher wählen")
    }

    // MARK: Download before flashing

    private var downloadCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Firmware wird geladen").font(.headline)
                Spacer()
                PercentText(value: firmware.progress)
                Button("Abbrechen", role: .cancel) { firmware.cancel() }
            }
            StudioBar(value: firmware.progress.map { $0 / 100 })
            HStack {
                Text(firmware.phase).lineLimit(1)
                Spacer()
                if firmware.expected > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(firmware.written), countStyle: .file) + " von "
                         + ByteCountFormatter.string(fromByteCount: Int64(firmware.expected), countStyle: .file))
                }
                if let mbits = firmware.mbits { Text(String(format: "· %.0f Mbit/s", mbits)) }
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text("Es wird nur geladen und geprüft – am Gerät ändert sich nichts. Danach erscheint „Flashen …“.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).card(tint: .accentColor)
    }

    private var configuratorMissing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Apple Configurator wird benötigt", systemImage: "puzzlepiece.extension").font(.headline)
            Text("Flashen und Reparieren nutzen Apples kostenloses „Apple Configurator“ (Werkzeug cfgutil).")
                .foregroundStyle(.secondary)
            HStack {
                Button("Im App Store öffnen") { NSWorkspace.shared.open(CfgUtil.appStore) }.buttonStyle(.borderedProminent)
                Button("Erneut prüfen") { Task { await store.refresh() } }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }
}

/// "Gut zu wissen" and "Neu suchen" next to the page title.
struct DeviceHeaderButtons: View {
    @ObservedObject var store: FlasherStore
    @ObservedObject var monitor = DeviceMonitor.shared
    @State private var showNotes = false
    var body: some View {
        HStack(spacing: 8) {
            Button("Gut zu wissen", systemImage: "lightbulb") { showNotes.toggle() }
                .popover(isPresented: $showNotes, arrowEdge: .bottom) { notes }
            Button("Neu suchen", systemImage: "arrow.clockwise") {
                Task {
                    await store.refresh()
                    for device in monitor.devices { await monitor.refreshDetails(device.id) }
                }
            }
            .help("Geräte neu suchen und Werte neu lesen").disabled(store.running || monitor.working)
        }
    }
    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Gut zu wissen", systemImage: "lightbulb").font(.headline)
            Text("• Nichts startet von selbst: erst **Firmware laden**, dann **Flashen …** drücken und bestätigen. Flashen löscht das Gerät und installiert die neueste von Apple freigegebene Version.")
            Text("• **Reparieren** zuerst versuchen, wenn die Daten bleiben sollen – laut Apple der erste Schritt für Geräte, die im Wiederherstellungsmodus hängen.")
            Text("• Der **Wiederherstellungsmodus** endet nach etwa 15 Minuten von selbst. Bei langsamem Internet die Firmware vorher laden oder den **DFU-Modus** nutzen.")
            Text("• War „Wo ist?“ aktiv, fragt das Gerät danach nach der Apple-ID des Besitzers (Aktivierungssperre).")
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 420)
    }
}
