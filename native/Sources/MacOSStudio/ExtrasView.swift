import SwiftUI
import StudioCore

@MainActor final class ExtrasState: ObservableObject {
    @Published var confirm: DeviceMonitor.Device?
    @Published var method: DFUGuide.Method = .faceIDiPhone
    @Published var guiding = false
    @Published var stepIndex = 0
    @Published var remaining = 0
    @Published var dfuReached = false
    @Published var confirmMacDFU = false
    @Published var confirmMacReboot = false
    @Published var showRestart = false
    var guideTask: Task<Void, Never>?
}

/// Extras: connected devices with their mode, recovery mode by plug-in or click, guided DFU, Mac DFU over USB-C.
struct ExtrasView: View {
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var photos: DevicePhotoStore
    /// Jumps to iPhone & iPad → Gerät (flash or repair the device that is now in DFU/recovery).
    var openDevice: () -> Void = {}
    /// Reads cfgutil's device list, so a device in the restore system is not shown as "locked".
    var refreshDevices: () -> Void = {}
    /// 0: iPhone & iPad, 1: Mac (USB-C), 2: MacTweaks, 3: Chrome-Erweiterungen – chosen in the sidebar.
    @Binding var tab: Int
    @StateObject private var state = ExtrasState()
    @StateObject private var chromeExtensions = ChromeExtensionStore()

    private var title: String {
        switch tab {
        case 2: "MacTweaks"
        case 3: String(localized: "Chrome-Erweiterungen")
        default: String(localized: "DFU & Wiederherstellung")
        }
    }
    private var subtitle: String {
        switch tab {
        case 2: String(localized: "Kleine Werkzeuge für deinen Mac – jedes einzeln, jederzeit als Shell-Skript exportierbar.")
        case 3: String(localized: "Eigene Erweiterungen für Google Chrome. OS Studio legt sie in einem festen Ordner ab, aus dem Chrome sie lädt, und aktualisiert ihn nach App-Updates.")
        default: String(localized: "Geräte in den Wiederherstellungs- oder DFU-Modus bringen – und wieder heraus.")
        }
    }
    private var inRecovery: [DeviceMonitor.USBDevice] { monitor.usbDevices.filter { $0.mode == .recovery } }
    private var inDFU: [DeviceMonitor.USBDevice] { monitor.usbDevices.filter { $0.mode == .dfu } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: title, subtitle: subtitle)
            if tab <= 1 {
                FilterChips(options: [String(localized: "iPhone & iPad"), String(localized: "Mac (USB-C)")], selection: $tab)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 3 {
                        ChromeExtensionView(store: chromeExtensions)
                    } else if tab == 2 {
                        MaintenanceView(store: MaintenanceStore.shared)
                    } else if tab == 1 {
                        macDFUCard
                    } else {
                        AutoRecoveryPanel(monitor: monitor, disabled: monitor.working)
                        connectedCard
                        HStack(alignment: .top, spacing: 16) {
                            dfuCard
                            buttonCards
                        }
                    }
                }
            }
        }
        .onAppear {
            monitor.start()
            if let type = monitor.devices.first?.productType, let found = DFUGuide.method(for: type) { state.method = found }
        }
        .onChange(of: monitor.devices) { devices in
            if let type = devices.first?.productType, let found = DFUGuide.method(for: type), !state.guiding { state.method = found }
        }
        .onChange(of: monitor.blockedCount) { count in if count > 0 { refreshDevices() } }
        .onChange(of: inDFU.count) { count in
            if count > 0 && state.guiding { state.dfuReached = true; stopGuide() }
        }
        .confirmationDialog("Wiederherstellungsmodus starten?", isPresented: Binding(get: { state.confirm != nil }, set: { if !$0 { state.confirm = nil } }), titleVisibility: .visible) {
            Button("Wiederherstellungsmodus starten") {
                if let device = state.confirm { Task { await monitor.enterRecovery(device) } }
                state.confirm = nil
            }
            Button("Abbrechen", role: .cancel) { state.confirm = nil }
        } message: {
            Text("„\(state.confirm?.name ?? "")“ startet neu und zeigt Laptop und Kabel. Dabei wird nichts gelöscht – erst eine Wiederherstellung im Finder würde das Gerät löschen. Mit „Normal starten“ kommt es wieder heraus.")
        }
        .alert("Hinweis", isPresented: Binding(get: { monitor.message != nil }, set: { if !$0 { monitor.message = nil } })) {
            Button("OK") { monitor.message = nil }
        } message: { Text(monitor.message ?? "") }
        .onDisappear { stopGuide() }
    }

    // MARK: Connected devices (normal, recovery, DFU in one list)

    private var connectedCard: some View {
        card(String(localized: "Angeschlossene Geräte"), "cable.connector") {
            if !monitor.available {
                Text("Apples Gerätedienst ist auf diesem Mac nicht verfügbar. Wiederherstellungs- und DFU-Modus werden trotzdem über USB erkannt.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if monitor.devices.isEmpty && inRecovery.isEmpty && inDFU.isEmpty && monitor.blockedCount == 0 && monitor.restoringCount == 0 {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Kein Gerät angeschlossen – iPhone oder iPad per USB-Kabel verbinden.").foregroundStyle(.secondary)
                }
                Text("Angesteckt, aber nichts erscheint? Ein länger gesperrtes Gerät gibt per USB keine Daten frei. Entsperren – oder per Tasten in den Wiederherstellungsmodus (rechts).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if monitor.restoringCount > 0 {
                deviceRow(photo: nil, symbol: "arrow.triangle.2.circlepath", title: String(localized: "Gerät im Restore-System"),
                          detail: String(localized: "Wird gerade wiederhergestellt – oder ist nach einem Abbruch dort hängen geblieben."), badge: (String(localized: "Restore"), .red),
                          note: String(localized: "Hängt es fest: in den DFU-Modus bringen und erneut flashen.")) {
                    Button("Zum Gerät …", systemImage: "bolt.fill") { openDevice() }.buttonStyle(.borderedProminent)
                }
            }
            if monitor.blockedCount > 0 {
                deviceRow(photo: nil, symbol: "lock.iphone", title: String(localized: "iPhone/iPad gesperrt"),
                          detail: String(localized: "Angesteckt, aber das Gerät gibt per USB keine Daten frei."), badge: (String(localized: "Gesperrt"), .orange),
                          note: String(localized: "Entsperren (ggf. „Erlauben“ bzw. „Vertrauen“ tippen) – dann geht es automatisch weiter. Ohne Code: per Tasten.")) {
                    Button("Tasten-Anleitung", systemImage: "hand.point.down") { state.showRestart = true }
                }
            }
            ForEach(monitor.devices) { device in
                deviceRow(photo: photos.image(for: device.productType), symbol: device.productType.hasPrefix("iPad") ? "ipad" : "iphone",
                          title: device.name,
                          detail: [device.modelName, device.version.isEmpty ? nil : "iOS \(device.version)"].compactMap { $0 }.joined(separator: " · "),
                          badge: (String(localized: "Normal"), .green), note: device.paired ? nil : String(localized: "Gesperrt oder nicht vertraut")) {
                    Button("Wiederherstellungsmodus", systemImage: "arrow.uturn.down.circle") { state.confirm = device }
                        .disabled(monitor.working)
                }
            }
            ForEach(inRecovery) { device in
                deviceRow(photo: nil, symbol: "laptopcomputer.and.iphone", title: String(localized: "Gerät im Wiederherstellungsmodus"),
                          detail: device.cpid.map { "CPID \($0)" } ?? "", badge: (String(localized: "Wiederherstellung"), .orange), note: nil) {
                    Button("Flashen …", systemImage: "bolt.fill") { openDevice() }.buttonStyle(.borderedProminent)
                    Button("Normal starten", systemImage: "power") { Task { await monitor.exitRecovery() } }
                        .disabled(monitor.working || !monitor.available)
                }
            }
            ForEach(inDFU) { device in
                deviceRow(photo: nil, symbol: "bolt.horizontal.circle", title: String(localized: "Gerät im DFU-Modus"),
                          detail: device.cpid.map { "CPID \($0)" } ?? "", badge: ("DFU", .purple), note: String(localized: "Zum Verlassen per Tasten neu starten (rechts)")) {
                    Button("Flashen …", systemImage: "bolt.fill") { openDevice() }.buttonStyle(.borderedProminent)
                    Button("Verlassen", systemImage: "hand.point.down") { state.showRestart = true }
                }
            }
        }
    }

    private func deviceRow<Actions: View>(photo: NSImage?, symbol: String, title: String, detail: String,
                                          badge: (String, Color), note: String?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 14) {
            Group {
                if let photo {
                    Image(nsImage: photo).resizable().interpolation(.high).scaledToFit().padding(4)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.blue)
                }
            }.frame(width: 72, height: 50)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text(badge.0).font(.caption2.weight(.semibold)).foregroundStyle(badge.1)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(badge.1.opacity(0.15), in: Capsule())
                }
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                if let note { Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            actions()
        }
        .padding(10).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Restart / recovery by buttons

    private var buttonCards: some View {
        VStack(spacing: 16) {
            buttonCard(String(localized: "Wiederherstellungsmodus"), "arrow.uturn.down.circle", .orange, DFUGuide.recoveryButtons(for: state.method))
            buttonCard(String(localized: "Heraus & neu starten"), "power", .green, DFUGuide.forceRestart(for: state.method))
            Text("Per Tasten geht es immer – auch gesperrt, ohne „Vertrauen“ und im DFU-Modus.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        .frame(width: 300)
    }
    private func buttonCard(_ title: String, _ symbol: String, _ color: Color, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title, symbol: symbol, color: color)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .card(tint: state.showRestart ? color : nil)
    }

    // MARK: DFU

    private var dfuCard: some View {
        let steps = DFUGuide.steps(for: state.method)
        let current = state.guiding ? state.stepIndex : nil
        let total = current.flatMap { steps.indices.contains($0) ? steps[$0].seconds : nil } ?? 10
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                CardTitle(String(localized: "DFU-Modus (geführt)"), symbol: "bolt.horizontal.circle", color: .purple)
                Spacer()
                Picker("Gerät", selection: $state.method) {
                    ForEach(DFUGuide.Method.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().frame(maxWidth: 280).disabled(state.guiding)
            }
            Text("DFU geht nur über die Tasten. Die App zählt die Schritte herunter und meldet, sobald es geklappt hat (Bildschirm bleibt schwarz).")
                .font(.callout).foregroundStyle(.secondary)
            if !inDFU.isEmpty || state.dfuReached {
                HStack {
                    Label(String(localized: "Gerät ist im DFU-Modus") + (inDFU.first?.cpid.map { " · CPID \($0)" } ?? "") + ". Tasten loslassen.",
                          systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.headline)
                    Spacer()
                    Button("Jetzt flashen …", systemImage: "bolt.fill") { openDevice() }.buttonStyle(.borderedProminent)
                }
                .padding(12).card(radius: 10, tint: .green)
            }
            HStack(alignment: .center, spacing: 24) {
                DFUIllustration(method: state.method, step: current,
                                progress: current == nil ? 0 : Double(state.remaining) / Double(max(total, state.remaining, 1)),
                                remaining: state.remaining)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        stepRow(index, step, current: current)
                    }
                }
            }
            HStack(spacing: 12) {
                if state.guiding {
                    Button("Abbrechen", role: .cancel) { stopGuide() }.controlSize(.large)
                } else {
                    Button("Anleitung starten", systemImage: "play.fill") { startGuide() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text("Gerät vorher per Kabel anschließen.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Apple-Logo? Zu lange gehalten – neu versuchen. Laptop und Kabel? Das ist der Wiederherstellungsmodus.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func stepRow(_ index: Int, _ step: DFUGuide.Step, current: Int?) -> some View {
        let done = current.map { index < $0 } ?? false, active = current == index
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.green : active ? Color.accentColor : Color.secondary.opacity(0.15))
                if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                else { Text(verbatim: "\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(active ? .white : .secondary) }
            }.frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.text).fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active || current == nil ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "\(step.seconds) s").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func startGuide() {
        monitor.start()
        state.dfuReached = false; state.stepIndex = 0; state.guiding = true
        let steps = DFUGuide.steps(for: state.method)
        state.guideTask = Task { @MainActor in
            for (index, step) in steps.enumerated() {
                state.stepIndex = index
                for second in stride(from: step.seconds, to: 0, by: -1) {
                    state.remaining = second
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                }
            }
            // Last step: keep holding until DFU is detected, up to 10 more seconds.
            for second in stride(from: 10, to: 0, by: -1) {
                state.remaining = second
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            state.guiding = false
            if inDFU.isEmpty {
                monitor.message = String(localized: "Der DFU-Modus wurde nicht erkannt. Gerät normal starten (bzw. eingeschaltet lassen) und die Anleitung erneut starten – das Timing ist entscheidend.")
            }
        }
    }
    private func stopGuide() { state.guideTask?.cancel(); state.guideTask = nil; state.guiding = false }

    // MARK: Mac DFU over USB-C

    private var macDFUCard: some View {
        card(String(localized: "Mac in DFU versetzen (USB-C)"), "bolt.horizontal.circle") {
            Text("Nur für einen zweiten Mac mit Apple Silicon: über den DFU-Port per USB-C-/Thunderbolt-Kabel verbunden, kann dieser Mac den anderen per Klick in den DFU-Modus versetzen oder neu starten – ohne Tasten. Für iPhone/iPad funktioniert das nicht.")
                .font(.callout).foregroundStyle(.secondary)
            Label("Experimentell und nicht getestet. Admin-Passwort nötig.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
            if !VDMTool.isAppleSilicon {
                Text("Dieser Mac hat Intel – die Funktion steht nur auf Apple-Silicon-Macs zur Verfügung.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Ziel-Mac in DFU versetzen", systemImage: "bolt.fill") { state.confirmMacDFU = true }
                        .buttonStyle(.borderedProminent).disabled(monitor.working)
                    Button("Ziel-Mac neu starten", systemImage: "power") { state.confirmMacReboot = true }
                        .disabled(monitor.working)
                    if monitor.working { ProgressView().controlSize(.small) }
                }
                Text("DFU-Port: bei MacBooks der Anschluss nahe dem Netzteil/MagSafe, beim Mac mini/Studio der Port nächst der Strombuchse.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Ziel-Mac in DFU versetzen?", isPresented: $state.confirmMacDFU, titleVisibility: .visible) {
            Button("In DFU versetzen") { Task { await monitor.sendMacVDM(reboot: false) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Der per DFU-Port verbundene zweite Mac wird in den DFU-Modus versetzt. Auf diesem Mac passiert nichts.") }
        .confirmationDialog("Ziel-Mac neu starten?", isPresented: $state.confirmMacReboot, titleVisibility: .visible) {
            Button("Neu starten") { Task { await monitor.sendMacVDM(reboot: true) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Der per DFU-Port verbundene zweite Mac startet neu.") }
    }

    private func card<Content: View>(_ title: String, _ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title, symbol: symbol)
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
