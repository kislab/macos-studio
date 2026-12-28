import AppKit
import SwiftUI
import UniformTypeIdentifiers
import StudioCore

/// iPhone & iPad flasher: restores a connected device (normal, recovery or DFU mode) with a chosen IPSW
/// through Apple Configurator's `cfgutil`. Erases the device; asks before anything is written.
@MainActor final class FlasherStore: ObservableObject {
    static let shared = FlasherStore()
    /// Redraw device names once new devices were learned (DeviceDiscoveryStore).
    private var learnedObserver: NSObjectProtocol?
    init() {
        learnedObserver = NotificationCenter.default.addObserver(forName: .devicesLearned, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }
    @Published var tool: String? = CfgUtil.locate()
    @Published var devices: [FlashDevice] = []
    @Published var scanning = false
    @Published var selected: String?                // ECID
    @Published var ipsw: URL?
    @Published var info: IPSWInfo?
    @Published var reading = false
    @Published var confirm = false
    @Published var confirmCancel = false
    @Published var running = false
    @Published var progress: Double?
    @Published var phase = ""
    /// Title of the running restore/erase for the workshop overview.
    private var jobTitle = ""
    @Published var log = ""
    @Published var result: Bool?                    // true = done, false = failed
    @Published var error: String?
    private var command: Command?
    private var steps = CfgUtil.StepProgress()
    /// "Schritt 3 von 7 · Name · 49 %" – detail line under the overall bar.
    @Published var stepInfo = ""
    /// IPSW file being installed right now (nil for revive / online restore).
    @Published var activeFile: URL?
    /// Full cfgutil output of the last failed job, saved under ~/Library/Logs/OS Studio.
    @Published var lastLogFile: URL?

    var device: FlashDevice? { devices.first { $0.ecid == selected } }
    var compatible: Bool { guard let device, let info else { return false }; return info.supports(device.productType) }
    var canFlash: Bool { tool != nil && compatible && ipsw != nil && !running }

    func refresh() async {
        tool = CfgUtil.locate()
        guard tool != nil, !scanning, !running else { return }
        scanning = true; defer { scanning = false }
        guard let list = await listDevices() else { return }
        devices = list
        publishRestoreECIDs()
        if device == nil { selected = devices.count == 1 ? devices[0].ecid : nil }
    }

    /// Lets the device monitor tell "stuck in / running the restore system" apart from "locked".
    private func publishRestoreECIDs() {
        var ids = Set(devices.filter { $0.udid == nil }.compactMap { CfgUtil.ecidValue($0.ecid) })
        if let active = activeECID.flatMap(CfgUtil.ecidValue) { ids.insert(active) }
        DeviceMonitor.shared.restoreECIDs = ids
    }

    private func listDevices() async -> [FlashDevice]? {
        guard let tool else { return nil }
        let result = try? await Command().run(tool, CfgUtil.listArguments, timeout: 30)
        guard let result, result.status == 0, !result.cancelled, !result.timedOut else { return nil }
        // cfgutil may print log lines before the JSON object.
        let json = result.output.firstIndex(of: "{").map { String(result.output[$0...]) } ?? result.output
        return CfgUtil.devices(fromList: Data(json.utf8))
    }

    /// After a dropped connection: wait until the device shows up again (any mode), up to `seconds`.
    private func waitForDevice(_ ecid: String, seconds: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        while Date() < deadline, !userCancelled {
            if let list = await listDevices() {
                devices = list
                if list.contains(where: { $0.ecid == ecid }) { return true }
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        return false
    }

    func chooseIPSW(startingIn folder: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "ipsw") { panel.allowedContentTypes = [type] }
        panel.directoryURL = folder
        panel.prompt = String(localized: "Auswählen")
        panel.message = String(localized: "IPSW-Datei für iPhone oder iPad wählen")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await select(url) }
    }

    func select(_ url: URL) async {
        guard url.pathExtension.lowercased() == "ipsw" else { error = String(localized: "Bitte eine .ipsw-Datei wählen."); return }
        ipsw = url; info = nil; result = nil; reading = true
        defer { reading = false }
        // Extract only the small plist into a private temp folder (it may be binary, so read it as Data).
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("OSStudio-IPSW-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        for entry in ["Restore.plist", "BuildManifest.plist"] {
            guard let out = try? await Command().run("/usr/bin/unzip", ["-o", "-q", url.path, entry, "-d", temp.path], timeout: 120),
                  out.status == 0, let data = try? Data(contentsOf: temp.appendingPathComponent(entry)) else { continue }
            if let parsed = IPSWInfo.parse(data) { info = parsed; return }
        }
        ipsw = nil
        error = String(localized: "„\(url.lastPathComponent)“ ist keine lesbare iPhone-/iPad-Firmware (IPSW).")
    }

    func flash(studio: StudioModel, firmware: FirmwareStore) async {
        guard let device, let ipsw, compatible,
              let args = CfgUtil.restoreArguments(ecid: device.ecid, ipsw: ipsw) else { return }
        lastWasRepair = false
        await execute(args, studio: studio, ecid: device.ecid, start: String(localized: "Wiederherstellung wird gestartet …"),
                      done: String(localized: "Fertig · \(device.modelName) mit \(info?.platform ?? "iOS") \(info?.version ?? "") wiederhergestellt"),
                      failure: String(localized: "Die Wiederherstellung ist fehlgeschlagen."),
                      history: (.flash, "\(device.modelName) · \(info?.platform ?? "iOS") \(info?.version ?? "")\(info.map { " (\($0.build))" } ?? "")"),
                      preflight: { [weak self] in try await self?.checkIPSW(ipsw, firmware: firmware) })
    }

    /// Before anything is written: the IPSW must match Apple's published SHA-1 (when Apple lists one).
    private func checkIPSW(_ file: URL, firmware: FirmwareStore) async throws {
        phase = String(localized: "Prüfsumme wird vor dem Flashen geprüft …"); progress = 0
        checkingChecksum = true
        defer { checkingChecksum = false }
        let cancelled = checkCancelled
        let outcome = try await firmware.checkBeforeFlash(file, isCancelled: { cancelled.value }) { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.checkingChecksum else { return }
                self.progress = fraction * 100
                self.stepInfo = String(localized: "Prüfsumme (SHA-1) · \(Int((fraction * 100).rounded())) %")
            }
        }
        if cancelled.value { throw CancellationError() }
        switch outcome {
        case .confirmed, .alreadyConfirmed:
            log += String(localized: "Prüfsumme von „\(file.lastPathComponent)“ stimmt mit Apples Angabe überein.\n")
        case .noReference:
            log += String(localized: "Für „\(file.lastPathComponent)“ veröffentlicht Apple keine Prüfsumme – Prüfung übersprungen.\n")
        case .mismatch:
            throw NSError(domain: "Flasher", code: 1, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "„\(file.lastPathComponent)“ stimmt nicht mit Apples Prüfsumme überein. Die Datei ist beschädigt oder verändert.\n\nDas Gerät wurde nicht verändert. Bitte die Datei löschen und die Firmware neu laden.")])
        }
        self.preflightNote = outcome
        progress = nil; stepInfo = ""
    }
    private let checkCancelled = CancelFlag()
    private var checkingChecksum = false
    /// Result of the last checksum check before flashing (shown in the progress card).
    @Published var preflightNote: FirmwareStore.Preflight?

    /// Device tab: ECID whose firmware is downloading right now. Downloading never flashes by itself,
    /// unless the user switched on "flash right after the download" below.
    @Published var pendingFlash: String?
    @Published var confirmFlash: (device: FlashDevice, item: Firmware)?

    /// Opt-in (device tab): flash right after the firmware finished downloading, without a second click.
    /// Off by default. A Mac or an active "Wo ist?" still always asks first (activation lock).
    @Published var autoFlashAfterDownload = UserDefaults.standard.bool(forKey: "autoFlashAfterDownload") {
        didSet { UserDefaults.standard.set(autoFlashAfterDownload, forKey: "autoFlashAfterDownload") }
    }

    /// Step 1 in the device tab: only downloads (SHA-1 checked) the firmware for this device.
    /// With "automatically install after download" on, it continues straight to the flash (see safety below).
    func download(for target: FlashDevice, _ item: Firmware, firmware: FirmwareStore, studio: StudioModel) async {
        guard !running, pendingFlash == nil, firmware.existing(item) == nil else { return }
        pendingFlash = target.ecid
        await firmware.start(item, studio: studio)
        pendingFlash = nil
        // Auto-install only after a confirmed, complete download.
        guard autoFlashAfterDownload, firmware.existing(item) != nil, !running else { return }
        let findMy = DeviceMonitor.shared.findMy(target)
        // Safety: a Mac (activation lock not readable over the cable) or a device with "Wo ist?" on
        // never erases unattended – it falls back to the one explicit confirmation.
        if DeviceDiscovery.isMac(target.productType) || findMy == true {
            confirmFlash = (target, item)
        } else {
            lastWasRepair = true
            historyNote = FindMyCheck.historyNote(findMy)
            await flashDownloaded(target, item, firmware: firmware, studio: studio)
        }
    }

    /// Step 2, only after the user pressed "Flashen" and confirmed: erases the device and installs the
    /// already downloaded IPSW. Stops on any failure without touching the device.
    func flashDownloaded(_ target: FlashDevice, _ item: Firmware, firmware: FirmwareStore, studio: StudioModel) async {
        guard !running, pendingFlash == nil, item.devices.contains(target.productType), let file = firmware.existing(item) else { return }
        selected = target.ecid
        await select(file)
        guard compatible else {
            error = String(localized: "„\(file.lastPathComponent)“ passt nicht zu \(target.modelName). Es wurde nichts verändert."); return
        }
        guard device != nil else {
            error = String(localized: "\(target.modelName) ist nicht mehr verbunden. Gerät wieder anstecken (DFU- oder Wiederherstellungsmodus) und erneut „Flashen“ drücken.")
            return
        }
        firmware.dismiss()
        await flash(studio: studio, firmware: firmware)
        lastWasRepair = true            // result belongs to the "Gerät" tab
    }

    /// ECID of the device a cfgutil job is running for (flash, revive or restore).
    @Published var activeECID: String?
    @Published var activeRepair: CfgUtil.Repair?
    @Published var confirmRevive: FlashDevice?
    @Published var confirmRestore: FlashDevice?
    /// Extra text for the next history entry, e.g. that Find My was on and the user flashed anyway.
    var historyNote = ""
    /// The last finished job was a revive/restore (its result belongs to the "Wiederherstellen" tab).
    @Published var lastWasRepair = false

    /// Apple Configurator's "Revive" (keeps data) or "Restore" with the newest signed iOS/iPadOS (erases).
    func repair(_ device: FlashDevice, _ action: CfgUtil.Repair, studio: StudioModel) async {
        guard let args = CfgUtil.repairArguments(ecid: device.ecid, action) else { return }
        activeRepair = action; lastWasRepair = true
        defer { activeRepair = nil }
        switch action {
        case .revive:
            await execute(args, studio: studio, ecid: device.ecid, start: String(localized: "Reparieren wird gestartet – das System wird neu installiert, Daten bleiben …"),
                          done: String(localized: "Fertig · \(device.modelName) repariert. Das Gerät startet neu."),
                          failure: String(localized: "Reparieren hat nicht geklappt. Als Nächstes „Wiederherstellen“ versuchen (löscht alle Daten)."),
                          history: (.repair, String(localized: "\(device.modelName) repariert (Daten bleiben)")))
        case .restoreLatest:
            await execute(args, studio: studio, ecid: device.ecid, start: String(localized: "Neueste Software wird von Apple geladen und installiert …"),
                          done: String(localized: "Fertig · \(device.modelName) mit der neuesten Software wiederhergestellt."),
                          failure: String(localized: "Die Wiederherstellung ist fehlgeschlagen."),
                          history: (.flash, String(localized: "\(device.modelName) · neueste Software")))
        }
    }

    private func execute(_ args: [String], studio: StudioModel, ecid: String, start: String, done: String, failure: String,
                         history: (kind: HistoryEntry.Kind, title: String),
                         preflight: (() async throws -> Void)? = nil) async {
        guard let tool, !running, !studio.busy, !studio.loading else { return }
        studio.busy = true; running = true; result = nil; progress = nil; log = ""; activeECID = ecid; lastLogFile = nil
        publishRestoreECIDs()
        steps = CfgUtil.StepProgress(); stepInfo = ""
        activeFile = args.firstIndex(of: "-I").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        phase = start; jobTitle = history.title
        // Keep the Mac (and its USB ports) awake for the whole restore.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: String(localized: "iPhone/iPad wird wiederhergestellt"))
        defer { studio.busy = false; running = false; command = nil; activeECID = nil; DockProgress.clear(); ProcessInfo.processInfo.endActivity(activity) }
        let attempts = 3
        userCancelled = false; checkCancelled.reset(); preflightNote = nil
        defer {
            // Only real outcomes: a run stopped before it started (guard above) never gets here.
            let note = historyNote; historyNote = ""
            if let result {
                ActivityLog.shared.record(history.kind, history.title,
                                          detail: ["ECID \(ecid)", ActivityLog.firstLine(phase), note].filter { !$0.isEmpty }.joined(separator: " · "), success: result)
            }
        }
        do {
            if let preflight {
                try await preflight()
                phase = start
            }
            var attempt = 1
            var out: CommandResult
            while true {
                let runner = Command(); command = runner
                out = try await runner.run(tool, args, timeout: 3 * 3600) { [weak self] chunk in
                    Task { @MainActor in self?.report(chunk) }
                }
                if out.cancelled || out.timedOut || out.status == 0 || attempt >= attempts || !CfgUtil.isRetryable(out.output) { break }
                // Dropped connection (typical with docks/hubs): wait for the device and try again by itself.
                lastLogFile = saveLog(out.output, args: args)
                attempt += 1
                steps = CfgUtil.StepProgress(); stepInfo = ""; progress = nil
                phase = String(localized: "Verbindung unterbrochen – warte auf das Gerät, dann Versuch \(attempt) von \(attempts) …")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !userCancelled, await waitForDevice(ecid, seconds: 180) else { break }
                phase = String(localized: "Versuch \(attempt) von \(attempts) läuft …")
            }
            if out.cancelled || userCancelled { phase = String(localized: "Abgebrochen – das Gerät startet ggf. im Wiederherstellungsmodus."); result = false; return }
            if out.timedOut { phase = String(localized: "Zeitüberschreitung"); result = false; error = String(localized: "Der Vorgang hat zu lange gedauert."); return }
            if out.status == 0 {
                progress = 100; result = true; phase = attempt > 1 ? done + " (im \(attempt). Versuch)" : done
            } else {
                result = false; phase = String(localized: "Fehlgeschlagen (Code \(String(out.status)))")
                let target = devices.first { $0.ecid == ecid }
                let hub = DeviceMonitor.shared.usbDevices.first { $0.locationID != nil && $0.locationID == target?.locationID }?.viaHub ?? false
                lastLogFile = saveLog(out.output, args: args)
                error = failure + "\n\n" + CfgUtil.failureReport(out.output, viaHub: hub)
                    + (lastLogFile.map { String(localized: "\n\nVollständiges Protokoll: \($0.path)") } ?? "")
            }
        } catch {
            result = false
            if error is CancellationError || userCancelled {
                phase = String(localized: "Abgebrochen – das Gerät wurde nicht verändert."); progress = nil; stepInfo = ""
            } else {
                phase = String(localized: "Fehlgeschlagen"); self.error = error.localizedDescription
            }
        }
        // `running` is still true here (reset by the defer), so list directly instead of refresh().
        if let list = await listDevices() { devices = list }
        activeECID = nil
        publishRestoreECIDs()
    }

    private var userCancelled = false
    func cancel() { userCancelled = true; checkCancelled.set(); command?.cancel() }

    private func saveLog(_ output: String, args: [String]) -> URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OS Studio", isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = folder.appendingPathComponent("cfgutil-\(stamp).log")
        let text = "cfgutil " + args.joined(separator: " ") + "\n\n" + output
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file
        } catch { return nil }
    }


    private func report(_ chunk: String) {
        guard running else { return }
        log += chunk
        if log.utf8.count > 200_000 { log = String(log.suffix(100_000)) }
        steps.consume(chunk)
        if let overall = steps.overall {
            // Step-wise output: one steady bar over all steps instead of the per-step percent.
            progress = overall; DockProgress.show(overall / 100, title: jobTitle, detail: phase)
            stepInfo = String(localized: "Schritt \(steps.step) von \(steps.total)") + (steps.title.isEmpty ? "" : " · \(steps.title)")
                + String(localized: " · \(Int(steps.stepPercent.rounded())) % dieses Schritts")
            if !steps.title.isEmpty { phase = steps.title }
        } else {
            if let value = CfgUtil.percent(in: chunk) { progress = value; DockProgress.show(value / 100, title: jobTitle, detail: phase) }
            if let line = CfgUtil.lastLine(in: chunk) { phase = line }
        }
    }
}

struct FlasherView: View {
    @ObservedObject var store: FlasherStore
    @ObservedObject var firmware: FirmwareStore
    @ObservedObject var studio: StudioModel
    @ObservedObject var monitor = DeviceMonitor.shared

    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.tool == nil { configuratorMissing } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        dropZone
                        HStack(alignment: .top, spacing: 14) {
                            ipswCard
                            deviceCard
                        }
                        if store.running || store.result != nil { progressCard }
                        actionBar
                        AutoRecoveryPanel(monitor: monitor, disabled: store.running)
                    }
                }
            }
        }
        .onChange(of: monitor.auto) { state in if case .done = state { Task { try? await Task.sleep(nanoseconds: 4_000_000_000); await store.refresh() } } }
        .task {
            monitor.start()
            await store.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !store.running { await store.refresh() }
            }
        }
        .confirmationDialog(FindMyCheck.title(store.device.flatMap { DeviceMonitor.shared.findMy($0) }, isMac: store.device.map { DeviceDiscovery.isMac($0.productType) } ?? false), isPresented: $store.confirm, titleVisibility: .visible) {
            let findMy = store.device.flatMap { DeviceMonitor.shared.findMy($0) }
            Button(findMy == true ? String(localized: "Trotzdem löschen und flashen") : String(localized: "Löschen und \(store.info?.platform ?? "iOS") \(store.info?.version ?? "") installieren"), role: .destructive) {
                store.historyNote = FindMyCheck.historyNote(findMy)
                Task { await store.flash(studio: studio, firmware: firmware) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text(verbatim: String(localized: "\(store.device?.modelName ?? "Gerät") (ECID \(store.device?.ecid ?? "–")) wird vollständig gelöscht und mit „\(store.ipsw?.lastPathComponent ?? "")“ neu installiert. Das Kabel während des Vorgangs nicht trennen.")
                 + "\n\n" + FindMyCheck.message(store.device.flatMap { DeviceMonitor.shared.findMy($0) }, isMac: store.device.map { DeviceDiscovery.isMac($0.productType) } ?? false))
        }
        .confirmationDialog("Vorgang abbrechen?", isPresented: $store.confirmCancel, titleVisibility: .visible) {
            Button("Abbrechen erzwingen", role: .destructive) { store.cancel() }
            Button("Weiter flashen", role: .cancel) {}
        } message: { Text("Ein Abbruch kann das Gerät im Wiederherstellungsmodus zurücklassen. Danach erneut flashen.") }
        .alert("Hinweis", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var configuratorMissing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Apple Configurator wird benötigt", systemImage: "puzzlepiece.extension").font(.headline)
            Text("Der Flasher nutzt Apples kostenloses „Apple Configurator“ (Werkzeug cfgutil), um IPSW-Dateien auf iPhone und iPad zu installieren.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Im App Store öffnen") { NSWorkspace.shared.open(CfgUtil.appStore) }.buttonStyle(.borderedProminent)
                Button("Erneut prüfen") { Task { await store.refresh() } }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .card()
    }

    /// Big target for dragging an .ipsw file from the Finder; a click opens the file dialog.
    private var dropZone: some View {
        VStack(spacing: 10) {
            IconTile(symbol: "doc.zipper", size: 60)
            Text("IPSW-Datei hierher ziehen").font(.title3.bold())
            HStack(spacing: 4) {
                Text("oder").foregroundStyle(.secondary)
                Button("Datei auswählen …") { store.chooseIPSW(startingIn: firmware.folder) }.buttonStyle(.link).disabled(store.running)
            }.font(.callout)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 26)
        .background(Color.accentColor.opacity(dropping ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor.opacity(dropping ? 0.9 : 0.45), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard !store.running, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.pathExtension.lowercased() == "ipsw" else { return }
                Task { @MainActor in await store.select(url) }
            }
            return true
        }
    }

    /// Warning and the one destructive button, kept apart from the file and device cards.
    private var actionBar: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Flashen löscht das Gerät vollständig. Daten behalten? Zuerst unter Gerät › Reparieren. Apple muss die gewählte Version noch signieren.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Löschen und flashen …", systemImage: "bolt.fill") { store.confirm = true }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .disabled(!store.canFlash || studio.busy || studio.loading)
        }
        .padding(16).card()
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(String(localized: "Ziel"), symbol: "iphone")
                Spacer()
                if store.scanning { ProgressView().controlSize(.small) }
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Geräte neu suchen").disabled(store.running)
            }
            if store.devices.isEmpty {
                Text("Kein Gerät gefunden. iPhone oder iPad per USB verbinden – im normalen Modus (entsperrt, „Vertrauen“ bestätigt), im Wiederherstellungs- oder im DFU-Modus.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Picker("Gerät", selection: $store.selected) {
                    Text("Bitte wählen").tag(String?.none)
                    ForEach(store.devices) { device in
                        Text([device.name.isEmpty ? nil : device.name, device.modelName, device.productType.isEmpty ? nil : device.productType, "ECID \(device.ecid)"]
                            .compactMap { $0 }.joined(separator: " · ")).tag(String?.some(device.ecid))
                    }
                }.labelsHidden().disabled(store.running)
                if let device = store.device {
                    HStack(spacing: 8) {
                        IconTile(symbol: device.productType.hasPrefix("iPad") ? "ipad" : "iphone", color: device.udid == nil ? .purple : .green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.modelName).font(.callout.weight(.semibold))
                            Text(device.udid == nil ? String(localized: "Wiederherstellung oder DFU") : String(localized: "Normal")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }

    private var matchingDownloads: [Firmware] {
        guard let type = store.device?.productType, !type.isEmpty else { return [] }
        return firmware.items.filter { $0.devices.contains(type) && firmware.existing($0) != nil }
    }

    private var ipswCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(String(localized: "Datei"), symbol: "doc.zipper")
                Spacer()
            }
            ForEach(matchingDownloads) { item in
                if let file = firmware.existing(item), store.ipsw != file {
                    Button("Geladene Firmware verwenden: \(item.platform) \(item.version) (\(item.build))", systemImage: "arrow.down.doc") {
                        Task { await store.select(file) }
                    }.disabled(store.running)
                }
            }
            if store.reading {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("IPSW wird gelesen …").font(.callout) }
            } else if let url = store.ipsw, let info = store.info {
                VStack(alignment: .leading, spacing: 4) {
                    Text(url.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text("\(info.platform) \(info.version) · Build \(info.build) · \(info.productTypes.count) Modell(e)")
                        .font(.caption).foregroundStyle(.secondary)
                    if let device = store.device {
                        if store.compatible {
                            Label("Passt zu \(device.modelName)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        } else if device.productType.isEmpty {
                            Label("Gerätemodell unbekannt – Gerät neu verbinden.", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Label("Passt nicht zu \(device.modelName) (\(device.productType))", systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            } else {
                Text("Noch keine Datei – oben hineinziehen, auswählen oder unter „Firmware laden“ herunterladen.").font(.callout).foregroundStyle(.secondary)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).card()
    }
    private var progressCard: some View { FlashProgressCard(store: store, title: String(localized: "Flashen")) }
}

/// Where the IPSW lies on this Mac – full path, selectable, with a Finder button.
struct IPSWLocation: View {
    let file: URL
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.zipper").foregroundStyle(.secondary)
            Text(file.path).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                .help(file.path)
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                .buttonStyle(.link).font(.caption)
        }
    }
}

/// Progress of a running cfgutil job (flash, revive, restore), with cancel and close.
struct FlashProgressCard: View {
    @ObservedObject var store: FlasherStore
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if store.running {
                    PercentText(value: store.progress)
                    Button("Abbrechen", role: .cancel) { store.confirmCancel = true }
                } else {
                    if store.result == false, let log = store.lastLogFile {
                        Button("Protokoll anzeigen") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                    }
                    Button("Schließen") { store.result = nil; store.phase = ""; store.progress = nil }
                }
            }
            if store.running { StudioBar(value: store.progress.map { $0 / 100 }) }
            else if store.result == true { StudioBar(value: 1, color: .green) }
            else if store.result == false, let value = store.progress { StudioBar(value: value / 100, color: .red) }
            HStack {
                if store.result == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if store.result == false { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                Text(store.phase).lineLimit(2)
                Spacer()
            }.font(.caption).foregroundStyle(.secondary)
            if store.running, !store.stepInfo.isEmpty {
                Text(store.stepInfo).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            if let file = store.activeFile {
                IPSWLocation(file: file)
            }
            switch store.preflightNote {
            case .confirmed?, .alreadyConfirmed?:
                Label("Prüfsumme stimmt mit Apples Angabe überein", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
            case .noReference?:
                Label("Apple veröffentlicht für diese Datei keine Prüfsumme – nicht geprüft", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
            default: EmptyView()
            }
            if store.running { Text("Kabel nicht trennen und den Mac nicht in den Ruhezustand versetzen.").font(.caption).foregroundStyle(.orange) }
        }.padding(16).card(tint: .accentColor)
    }
}
