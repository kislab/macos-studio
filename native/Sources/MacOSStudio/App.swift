import SwiftUI
import AppKit
import StudioCore

@MainActor final class StartupState: ObservableObject {
    @Published var starting = true
    @Published var phase = String(localized: "Lade Katalog …")
    /// 0 catalog, 1 update check, 2 ready – drives the steps on the start screen.
    @Published var step = 0
    @Published var showChanges = false
    var started = false
}

struct MacOSStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = StudioModel()
    @StateObject private var updates = AppUpdates()
    @StateObject private var startup = StartupState()
    var body: some Scene {
        WindowGroup("OS Studio") {
            Group {
                if startup.starting {
                    SplashView(startup: startup).transition(.opacity)
                } else {
                    StudioView(updates: updates, model: model).transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.45), value: startup.starting)
            .overlay(alignment: .bottomTrailing) { LicenseMark() }
                .frame(minWidth: 980, minHeight: 720)
                .sheet(isPresented: $startup.showChanges) {
                    VStack(alignment: .leading, spacing: 18) {
                        Label("Was ist neu in OS Studio?", systemImage: "sparkles").font(.title2.bold())
                        ScrollView {
                            Text((Bundle.module.url(forResource: "CHANGELOG", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }) ?? String(localized: "Änderungsprotokoll nicht verfügbar."))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack { Spacer(); Button("Weiter") { startup.showChanges = false }.keyboardShortcut(.defaultAction) }
                    }.padding(28).frame(width: 620, height: 460)
                }
                .task {
                    guard !startup.started else { return }
                    startup.started = true
                    delegate.model = model
                    updates.isBusy = { model.busy || model.loading || model.scanning || model.localScanning || MaintenanceStore.shared.working }
                    await model.loadCatalog()
                    Task { await model.refreshDevices() }        // new iPhones/iPads/Macs, at most once a day, in the background
                    startup.step = 1
                    startup.phase = String(localized: "Prüfe auf Updates …")
                    await updates.checkOnLaunch()
                    let deadline = Date().addingTimeInterval(15)
                    while updates.startupPending && Date() < deadline {
                        do { try await Task.sleep(nanoseconds: 100_000_000) }
                        catch { break }
                    }
                    startup.step = 2
                    startup.phase = String(localized: "Bereit")
                    try? await Task.sleep(nanoseconds: 450_000_000)   // let the last step tick off
                    startup.starting = false
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
                    if UserDefaults.standard.string(forKey: "lastChangelogBuild") != build {
                        UserDefaults.standard.set(build, forKey: "lastChangelogBuild")
                        startup.showChanges = UserDefaults.standard.object(forKey: AppSettings.showChangelogKey) as? Bool ?? true
                    }
                }
        }
        .defaultSize(width: 1140, height: 850)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Änderungsprotokoll …") { startup.showChanges = true }
                Button("Einstellungen …") { model.section = "settings" }.keyboardShortcut(",", modifiers: .command)
                Button("Nach Updates suchen …") { updates.check() }
                    .disabled(!updates.canCheck || model.busy)
            }
            CommandGroup(after: .help) {
                Button("Feedback senden …") { StudioView.sendFeedback() }
                Button("Diagnose exportieren …") { model.exportDiagnostics() }
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var model: StudioModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows { window.delegate = self }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let maintenance = MaintenanceStore.shared.working
        guard model?.busy == true || maintenance else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Ein Vorgang läuft noch")
        alert.informativeText = maintenance ? String(localized: "Bitte das MacTweaks-Werkzeug im Terminal abschließen lassen oder abbrechen.") : model?.flashing == true ? String(localized: "Bitte die USB-Erstellung abschließen lassen.") : String(localized: "Bitte den Download zuerst abbrechen.")
        alert.runModal()
        return .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        applicationShouldTerminate(NSApp) == .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor final class ViewState: ObservableObject {
    @Published var manual = false
    @Published var expandedVersions: Set<String> = []
    @Published var version = ""
    @Published var confirmErase = false
    @Published var details = false
    @Published var macCategory = UserDefaults.standard.string(forKey: "macCategoryFilter") ?? "Alle" {
        didSet { UserDefaults.standard.set(macCategory, forKey: "macCategoryFilter") }
    }
    @Published var macYear = UserDefaults.standard.integer(forKey: "macYearFilter") {
        didSet { UserDefaults.standard.set(macYear, forKey: "macYearFilter") }
    }
    @Published var trashTarget: LocalInstaller?
    @Published var confirmTrash = false
    @Published var confirmCancelUSB = false
    /// Extras area chosen in the sidebar: 0 iPhone & iPad, 1 Mac (USB-C), 2 MacTweaks, 3 Chrome.
    @Published var extrasTab = 0
}

struct StudioView: View {
    @ObservedObject var updates: AppUpdates
    @ObservedObject var model: StudioModel
    @StateObject private var ui = ViewState()
    @StateObject private var firmware = FirmwareStore()
    @StateObject private var flasher = FlasherStore()
    @StateObject private var photos = DevicePhotoStore()
    @StateObject private var monitor = DeviceMonitor.shared
    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .tint(.blue)
        .task { await photos.refresh() }   // Apple's device photos, cached locally; loaded once at launch
        .alert("Hinweis", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil; model.privacyPane = nil } })) {
            if model.privacyPane != nil {
                Button("Datenschutzeinstellungen öffnen") { model.error = nil; model.openPrivacySettings(); model.privacyPane = nil }
            }
            Button("OK") { model.error = nil; model.privacyPane = nil }
        } message: { Text(model.error ?? "") }
        .sheet(isPresented: $ui.manual) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Version anfordern").font(.title2.bold())
                Text("Die Verfügbarkeit einer manuell eingegebenen Version ist nicht geprüft.").foregroundStyle(.secondary)
                TextField("Zum Beispiel 15.7.2", text: $ui.version).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Abbrechen") { ui.manual = false }
                    Spacer()
                    Button("Laden") {
                        ui.manual = false
                        let item = Installer(title: "macOS", version: ui.version.trimmingCharacters(in: .whitespaces))
                        Task { await model.download(item) }
                    }.buttonStyle(.borderedProminent).disabled(!Installer.validVersion(ui.version.trimmingCharacters(in: .whitespaces)))
                }
            }.padding(28).frame(width: 440)
        }
        .confirmationDialog("Installer in den Papierkorb verschieben?", isPresented: $ui.confirmTrash, titleVisibility: .visible) {
            Button("In den Papierkorb", role: .destructive) {
                if let item = ui.trashTarget { Task { await model.trashLocal(item) } }
                ui.trashTarget = nil
            }
            Button("Abbrechen", role: .cancel) { ui.trashTarget = nil }
        } message: {
            Text("\(ui.trashTarget?.name ?? "")\n\(ui.trashTarget?.path ?? "")\n\nDer Installer kann anschließend über den Papierkorb wiederhergestellt werden. Dein installiertes macOS wird nicht gelöscht.")
        }
        .confirmationDialog("USB-Erstellung abbrechen?", isPresented: $ui.confirmCancelUSB, titleVisibility: .visible) {
            Button("Abbrechen", role: .destructive) { model.cancelTerminalJob() }
            Button("Weiter erstellen", role: .cancel) {}
        } message: {
            Text("Vor dem Löschen bleibt der USB-Stick unverändert. Läuft createinstallmedia bereits, ist der Stick danach unvollständig und muss neu erstellt werden.")
        }
        .confirmationDialog("USB-Laufwerk vollständig löschen?", isPresented: $ui.confirmErase, titleVisibility: .visible) {
            Button("Laufwerk löschen und Installer erstellen", role: .destructive) { ui.details = true; Task { await model.flash() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Alle Daten auf „\(model.disk?.name ?? "")“ (\(model.disk?.mount ?? ""), \(String(format: "%.1f", (model.disk?.bytes ?? 0) / 1e9)) GB) werden gelöscht. APFS wird bei einem Container mit genau einem Volume automatisch als Mac OS Extended vorbereitet. Danach öffnet sich Terminal: Dort das Mac-Passwort eingeben, der Installer wird anschließend geschrieben.")
        }
    }
    /// Opens the default mail app with recipient and subject prefilled; app and macOS version help with replies.
    static func sendFeedback() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = "mail@seitzke.com"
        mail.queryItems = [
            URLQueryItem(name: "subject", value: "Feedback zu MacOSStudio"),
            URLQueryItem(name: "body", value: "\n\n\n—\nOS Studio \(version) (Build \(build))\nmacOS \(os)")
        ]
        guard let url = mail.url else { return }
        NSWorkspace.shared.open(url)
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("OS Studio").font(.headline)
                    Text("Installer, USB & Firmware").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 12)
            ScrollView { sidebarLinks }
            if let version = updates.availableVersion {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Update verfügbar", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.blue)
                    Text("Version " + version).font(.caption).foregroundStyle(.secondary)
                    Button("Update öffnen …") { updates.check() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!updates.canCheck || model.busy || model.loading || model.scanning || model.localScanning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 6)
            }
            Divider().padding(.vertical, 6)
            navigation(.settings, String(localized: "Einstellungen"), "gearshape")
            Button { Self.sendFeedback() } label: {
                Label("Feedback senden …", systemImage: "envelope")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Öffnet dein E-Mail-Programm mit einer Nachricht an Kevin")
        }.padding(.horizontal, 10).padding(.bottom, 12)
            .navigationSplitViewColumnWidth(min: 250, ideal: 256)
    }
    private var detail: some View {
        VStack(alignment: .leading, spacing: 20) {
            if model.section == "home" { HomeView(model: model, updates: updates, monitor: monitor, open: go) }
            else if model.section == "download" { downloader }
            else if model.section == "local" { localLibrary }
            else if model.section == "compatibility" { compatibility }
            else if model.section == "firmware" { FirmwareView(store: firmware, flasher: flasher, studio: model, photos: photos) }
            else if model.section == "extras" { ExtrasView(monitor: monitor, photos: photos, openDevice: { firmware.section = .device; model.section = "firmware" },
                                                               refreshDevices: { Task { await flasher.refresh() } }, tab: $ui.extrasTab) }
            else if model.section == "settings" { SettingsView(updates: updates, model: model, firmware: firmware, photos: photos, discovery: model.discovery) }
            else { usb }
            if !model.activeTitle.isEmpty { activity }
        }
        .padding(28)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    private var sidebarLinks: some View {
        VStack(alignment: .leading, spacing: 2) {
            navigation(.home, String(localized: "Übersicht"), "house")
            sidebarGroup("Mac")
            navigation(.download, String(localized: "Installer laden"), "arrow.down.circle", count: model.installers.isEmpty ? nil : model.filteredInstallers.count)
            navigation(.local, String(localized: "Installer lokal"), "internaldrive", count: model.localItems.isEmpty ? nil : model.localItems.count)
            navigation(.findMac, String(localized: "Mac suchen"), "laptopcomputer")
            navigation(.usb, String(localized: "USB erstellen"), "externaldrive")
            sidebarGroup(String(localized: "iPhone & iPad"))
            navigation(.device, String(localized: "Gerät"), "iphone", badge: deviceBadge)
            navigation(.firmware, String(localized: "Firmware laden"), "arrow.down.app")
            navigation(.flasher, String(localized: "Flasher (IPSW)"), "bolt")
            sidebarGroup(String(localized: "Werkzeuge"))
            navigation(.modes, String(localized: "DFU & Wiederherstellung"), "bolt.horizontal.circle")
            navigation(.tweaks, "MacTweaks", "wrench.and.screwdriver")
            navigation(.chrome, String(localized: "Chrome-Erweiterungen"), "puzzlepiece.extension")
        }
    }
    /// Opens a page: from the sidebar, the home page or other buttons.
    private func go(_ target: Destination) {
        switch target {
        case .home: model.section = "home"
        case .download: model.section = "download"
        case .local: model.section = "local"
        case .findMac: model.section = "compatibility"
        case .usb: model.section = "usb"
        case .device: firmware.section = .device; model.section = "firmware"
        case .firmware: firmware.section = .download; model.section = "firmware"
        case .flasher: firmware.section = .flasher; model.section = "firmware"
        case .modes: if ui.extrasTab > 1 { ui.extrasTab = 0 }; model.section = "extras"
        case .tweaks: ui.extrasTab = 2; model.section = "extras"
        case .chrome: ui.extrasTab = 3; model.section = "extras"
        case .settings: model.section = "settings"
        }
    }
    private func isActive(_ target: Destination) -> Bool {
        switch target {
        case .home: model.section == "home"
        case .download: model.section == "download"
        case .local: model.section == "local"
        case .findMac: model.section == "compatibility"
        case .usb: model.section == "usb"
        case .device: model.section == "firmware" && firmware.section == .device
        case .firmware: model.section == "firmware" && firmware.section == .download
        case .flasher: model.section == "firmware" && firmware.section == .flasher
        case .modes: model.section == "extras" && ui.extrasTab <= 1
        case .tweaks: model.section == "extras" && ui.extrasTab == 2
        case .chrome: model.section == "extras" && ui.extrasTab == 3
        case .settings: model.section == "settings"
        }
    }
    /// Mode of a plugged-in iPhone/iPad, shown next to "Gerät".
    private var deviceBadge: (String, Color)? {
        if monitor.usbDevices.contains(where: { $0.mode == .dfu }) { return ("DFU", .purple) }
        if monitor.usbDevices.contains(where: { $0.mode == .recovery }) { return (String(localized: "Wiederh."), .orange) }
        if !monitor.devices.isEmpty { return ("●", .green) }
        return nil
    }
    private func sidebarGroup(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
    }
    private func navigation(_ target: Destination, _ title: String, _ symbol: String, count: Int? = nil, badge: (String, Color)? = nil) -> some View {
        let active = isActive(target)
        return Button { go(target) } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 20)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let badge { StatusBadge(text: badge.0, color: badge.1) }
                else if let count {
                    Text(verbatim: "\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 1).background(.quaternary, in: Capsule())
                }
            }
            .fontWeight(active ? .semibold : .regular)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func heading(_ title: String, _ subtitle: String) -> some View {
        PageHeader(title: title, subtitle: subtitle)
    }
    private var downloader: some View {
        VStack(alignment: .leading, spacing: 18) {
            heading(String(localized: "Dein nächstes macOS."), String(localized: "Offizielle Installer. Klare Fortschritte. Bereit für deinen USB-Stick."))
            HStack {
                TextField("Name, Version oder Build suchen", text: $model.query).textFieldStyle(.roundedBorder)
                Button { Task { await model.loadCatalog() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Apple-Katalog neu laden").disabled(model.loading || model.busy)
                Button("Version eingeben") { ui.manual = true }.disabled(model.loading || model.busy)
            }
            if model.query.isEmpty, model.selectedMac.isEmpty, let item = model.recommendedInstaller { recommendation(item) }
            HStack(spacing: 16) {
                Picker("Anzeigen", selection: Binding(get: { !model.showOtherMacInstallers }, set: { model.showOtherMacInstallers = !$0 })) {
                    Text("Für diesen Mac").tag(true)
                    Text("Alle").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("„Für diesen Mac“ blendet Builds aus, die Apple nur für andere Macs anbietet.")
                Picker("Ziel-Mac", selection: $model.selectedMac) {
                    Text("Alle angebotenen Installer").tag("")
                    ForEach(model.models) { Text($0.name).tag($0.id) }
                }
                if !model.selectedMac.isEmpty { Button("Zurücksetzen") { model.selectedMac = "" } }
            }
            if model.loading { ProgressView(model.catalogStatus).padding() }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(InstallerGroup.groups(model.filteredInstallers)) { group in
                        VStack(alignment: .leading, spacing: 12) {
                            installerRow(group.primary, compact: false)
                            if !group.others.isEmpty {
                                DisclosureGroup(isExpanded: Binding(get: { ui.expandedVersions.contains(group.id) },
                                                                    set: { if $0 { ui.expandedVersions.insert(group.id) } else { ui.expandedVersions.remove(group.id) } })) {
                                    VStack(spacing: 8) {
                                        ForEach(group.others) { item in
                                            installerRow(item, compact: true)
                                                .padding(12).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                                        }
                                    }.padding(.top, 6)
                                } label: {
                                    Text(group.others.count == 1 ? String(localized: "1 weiterer Build dieser Version für bestimmte Macs")
                                                                 : String(localized: "\(group.others.count) weitere Builds dieser Version für bestimmte Macs"))
                                        .font(.callout).foregroundStyle(.secondary)
                                }.padding(.leading, 74)
                            }
                        }.padding(16).card()
                    }
                    if !model.loading && model.filteredInstallers.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "magnifyingglass").font(.largeTitle)
                            Text("Keine passenden Installer").font(.headline)
                            Text("Filter ändern oder den Apple-Katalog erneut laden.").foregroundStyle(.secondary)
                        }.padding(40).frame(maxWidth: .infinity)
                    }
                }
            }
            Text(model.catalogStatus).font(.caption).foregroundStyle(.secondary)
        }
    }
    /// Design A: the newest installer Apple offers for this Mac, with the two usual next steps.
    private func recommendation(_ item: Installer) -> some View {
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { Double($0) }
        let running = HostSystem.relation(version: item.version, build: item.build) == .installed
        return HStack(spacing: 18) {
            InstallerArtwork(title: item.title).frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("Empfohlen für diesen Mac").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                    if running { StatusBadge(text: String(localized: "Installiert"), color: .green) }
                }
                Text("\(item.title) \(item.version)").font(.title2.bold())
                Text(free.map { String(localized: "Build \(item.build) · \(String(format: "%.1f", item.bytes / 1e9)) GB · \(String(format: "%.0f", $0 / 1e9)) GB frei") }
                     ?? String(localized: "Build \(item.build) · \(String(format: "%.1f", item.bytes / 1e9)) GB"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("USB-Stick erstellen", systemImage: "externaldrive") { go(.usb) }
                .controlSize(.large)
            if model.canResume(item) {
                Button("Fortsetzen", systemImage: "arrow.clockwise") { Task { await model.download(item) } }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || model.loading)
            } else {
                Button("Laden", systemImage: "arrow.down") { Task { await model.download(item) } }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || model.loading)
            }
        }
        .padding(18)
        .background(LinearGradient(colors: [Color.accentColor.opacity(0.12), Color.accentColor.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor.opacity(0.25)))
    }
    private func targetMacs(_ item: Installer) -> (text: String, all: String)? {
        guard !item.offeredForThisMac, let summary = MacBoards.summary(for: item.supportedDevices, in: model.macBoards) else { return nil }
        let all = MacBoards.names(for: item.supportedDevices, in: model.macBoards).map(\.name).joined(separator: "\n")
        let text: String
        switch summary {
        case .names(let names): text = names.count == 1 ? names[0] : String(localized: "\(names[0]) und \(names[1])")
        case .types(let types): text = types.map { $0.count == 1 ? $0.type : "\($0.count) × \($0.type)" }.joined(separator: ", ")
        case .many(let count): text = String(localized: "\(count) Mac-Modelle")
        }
        return (text, all)
    }
    private func installerRow(_ item: Installer, compact: Bool) -> some View {
        HStack(spacing: 16) {
            if !compact {
                InstallerArtwork(title: item.title).frame(width: 58, height: 58)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !compact { Text(item.title).font(.headline) }
                Text("\(item.version)  ·  Build \(item.build)").font(compact ? .callout.weight(.medium) : .subheadline).foregroundStyle(compact ? .primary : .secondary)
                Text(String(format: "%.2f GB", item.bytes / 1e9)).font(.caption).foregroundStyle(.secondary)
                if item.assembledFromParts && StudioModel.hostIsARM {
                    Label("USB-Stick nur an einem Intel-Mac möglich", systemImage: "cpu")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Macs mit Apple-Chip starten das createinstallmedia dieser älteren Versionen nicht mehr. Laden geht hier; den USB-Stick mit der fertigen Installer-App an einem Intel-Mac erstellen.")
                }
                let host = HostSystem.relation(version: item.version, build: item.build)
                if host == .installed {
                    Label("Läuft bereits auf diesem Mac", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                        .help("Genau diese Version und dieser Build sind auf diesem Mac installiert.")
                } else if !item.offeredForThisMac && host == .sameVersion {
                    Label("Version \(item.version) schon auf diesem Mac · dieser Build ist für andere Macs", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Dein Mac hat macOS \(HostSystem.version) bereits (Build \(HostSystem.build)). Apple erstellt für manche Macs eigene Builds derselben Version. Dieser Build ist für andere Macs und kann für deren USB-Stick als Apple-Paket geladen werden.")
                } else if !item.offeredForThisMac && host == .olderThanHost {
                    Label("Neuere Version schon auf diesem Mac (\(HostSystem.version)) · dieser Build ist für andere Macs", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Dein Mac hat bereits macOS \(HostSystem.version). Apple bietet diesen älteren Build deshalb nicht für diesen Mac an. Er kann für USB-Sticks anderer Macs als Apple-Paket geladen werden.")
                } else if !item.offeredForThisMac {
                    Label("Nicht für diesen Mac · für andere Macs als Apple-Paket", systemImage: "shippingbox")
                        .font(.caption).foregroundStyle(.orange)
                        .help(item.assembledFromParts
                              ? "Apple bietet diese ältere Version für diesen Mac nicht an. Die Installationsdateien werden direkt aus Apples Katalog geladen, jede gegen Apples Prüfsumme geprüft und zu einer Installer-App für USB-Sticks anderer Macs zusammengesetzt. Kein Administratorpasswort nötig."
                              : "Apple bietet diese Version für diesen Mac nicht an. Sie wird direkt aus Apples Katalog geladen, geprüft und als Installer-App für USB-Sticks anderer Macs erstellt. Dafür ist das Administratorpasswort nötig.")
                }
                if host != .installed, let target = targetMacs(item) {
                    Label("Für: \(target.text)", systemImage: "laptopcomputer")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .help(target.all)
                }
            }
            Spacer()
            if model.canResume(item) {
                Button("Verwerfen", systemImage: "trash") { model.discardPartial(item) }
                    .disabled(model.busy || model.loading)
                    .help("Bereits geladene Teile dieses Installers löschen und später von vorn laden.")
                Button("Fortsetzen", systemImage: "arrow.clockwise") { Task { await model.download(item) } }
                    .buttonStyle(.borderedProminent).disabled(model.busy || model.loading)
                    .help("Der letzte Download wurde unterbrochen. Lädt ab der Abbruchstelle weiter.")
            } else {
                Button("Laden", systemImage: "arrow.down") { Task { await model.download(item) } }
                    .buttonStyle(.borderedProminent).disabled(model.busy || model.loading)
            }
        }
    }
    private var localLibrary: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(String(localized: "Deine Installer auf dem Mac."), String(localized: "Vorhandene Installations-Apps öffnen, für USB verwenden oder entfernen."))
            HStack {
                Label("\(model.localItems.count) lokale Installer", systemImage: "internaldrive").font(.headline)
                Spacer()
                Button("Suchordner merken …") { model.chooseSearchFolder() }
                    Button("Installer auswählen …") { model.chooseInstaller() }.disabled(model.busy || model.localScanning)
                Button("Aktualisieren", systemImage: "arrow.clockwise") { Task { await model.scanLocal() } }
                    .disabled(model.localScanning || model.busy)
            }
            Text("Suche in Programme und deinen gemerkten Ordnern. Downloads oder Schreibtisch kannst du einmalig über „Suchordner merken“ freigeben.")
                .font(.caption).foregroundStyle(.secondary)
            if model.localScanning { ProgressView("Installer und Größen werden ermittelt …") }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.localItems) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 16) {
                                InstallerArtwork(title: item.name).frame(width: 58, height: 58)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.name).font(.headline)
                                    Text(item.bytes.map { String(format: "%.2f GB", Double($0) / 1e9) } ?? String(localized: "Größe nicht vollständig lesbar")).foregroundStyle(.secondary)
                                    if let issue = item.preparationIssue {
                                        Label("Unvollständig · nicht für USB verwendbar", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption).foregroundStyle(.orange).help(issue)
                                    } else {
                                        Text("Installationsdaten vorhanden").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(item.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer()
                            }
                            HStack {
                                Button("Im Finder", systemImage: "folder") { NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: "") }
                                Button("Prüfen", systemImage: "checkmark.seal") { Task { await model.verifyLocal(item) } }
                                    .disabled(model.busy || model.verifyingLocal || model.localScanning)
                                    .help("Prüft, ob die Installationsdaten vollständig sind.")
                                Button("Für USB verwenden", systemImage: "externaldrive") {
                                    model.selectedInstaller = item.path; model.section = "usb"
                                }.disabled(model.busy || item.preparationIssue != nil)
                                Spacer()
                                Button("Löschen …", systemImage: "trash", role: .destructive) {
                                    ui.trashTarget = item; ui.confirmTrash = true
                                }.disabled(model.busy || model.localScanning)
                            }
                        }.padding(18).card()
                    }
                    if !model.localScanning && model.localItems.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "internaldrive").font(.system(size: 38)).foregroundStyle(.secondary)
                            Text("Keine lokalen Installer gefunden").font(.headline)
                            Text("Lade einen Installer von Apple oder wähle eine vorhandene Installer-App aus.").foregroundStyle(.secondary)
                            Button("Installer laden") { model.section = "download" }
                        }.padding(40).frame(maxWidth: .infinity)
                    }
                }
            }
            if !model.localNotice.isEmpty { Text(model.localNotice).font(.callout).foregroundStyle(.secondary) }
            Text("Löschen verschiebt nur die ausgewählte Installer-App in den Papierkorb. Während eines laufenden Vorgangs ist Löschen gesperrt.")
                .font(.caption).foregroundStyle(.secondary)
        }.task { await model.scanLocal() }
    }
    @ViewBuilder private var serialInfo: some View {
        switch model.serialState {
        case .searching:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Seriennummer wird bei Apple nachgeschlagen …") }
                .font(.caption).foregroundStyle(.secondary)
        case .found(_, let name, _):
            Label("Seriennummer erkannt: \(name)", systemImage: "checkmark.seal").font(.caption).foregroundStyle(.green)
        case .unmatched(_, let name):
            Label("Apple meldet „\(name)“. Dieses Modell fehlt in der Datenbank – bitte über Modell oder Baujahr auswählen.", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.orange)
        case .randomized:
            Label("Diese Seriennummer enthält kein Modell: Seit 2021 vergibt Apple zufällige 10-stellige Seriennummern. Suche stattdessen nach der Modellnummer (z. B. A2337, klein auf der Unterseite) oder der Modellkennung (Systeminformationen, z. B. Mac14,2). Sitzt du an dem Mac, genügt „Meinen Mac erkennen“.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(.orange).lineLimit(4)
        case .unknown:
            Label("Apple kennt diese Seriennummer nicht. Bitte Eingabe prüfen oder nach Modellnummer suchen.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        case .failed:
            Label("Apple ist gerade nicht erreichbar. Bitte später erneut versuchen oder nach Modellnummer suchen.", systemImage: "wifi.exclamationmark")
                .font(.caption).foregroundStyle(.orange)
        case .idle:
            EmptyView()
        }
    }
    private var visibleMacs: [MacModel] {
        model.filteredModels.filter {
            (ui.macCategory == "Alle" || $0.category == ui.macCategory) &&
            (ui.macYear == 0 || $0.year == ui.macYear)
        }.sorted { $0.year > $1.year }
    }
    private var compatibility: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(String(localized: "Mac suchen"), String(localized: "Mac auswählen und passende macOS-Installer finden."))
            HStack(spacing: 16) {
                Image(systemName: "laptopcomputer.and.arrow.down").font(.system(size: 30)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Du sitzt gerade an diesem Mac?").font(.headline)
                    Text("Wir lesen die Modellkennung automatisch aus.").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if model.detectingMac { ProgressView().controlSize(.small) }
                Button("Meinen Mac erkennen") {
                    ui.macCategory = "Alle"; ui.macYear = 0
                    Task { await model.detectMac() }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.detectingMac)
            }.padding(18).card(tint: .accentColor)
            VStack(alignment: .leading, spacing: 10) {
                Text("Oder einen anderen Mac auswählen").font(.headline)
                HStack {
                    TextField("Modell, Modellnummer oder Seriennummer suchen", text: $model.modelQuery)
                        .textFieldStyle(.roundedBorder)
                        .task(id: model.modelQuery) {
                            model.resetSerialStateIfStale()
                            do { try await Task.sleep(nanoseconds: 600_000_000) }
                            catch { return }
                            if model.serialSearchAvailable {
                                ui.macCategory = "Alle"; ui.macYear = 0
                                await model.searchSerial()
                            } else { model.serialState = .idle }
                        }
                        .onSubmit {
                            if model.serialSearchAvailable {
                                ui.macCategory = "Alle"; ui.macYear = 0
                                Task { await model.searchSerial() }
                            }
                        }
                    Picker("Modell", selection: $ui.macCategory) {
                        Text("Alle Modelle").tag("Alle")
                        ForEach(Array(Set(model.models.map(\.category))).sorted(), id: \.self) { Text($0).tag($0) }
                    }.frame(width: 210)
                    Picker("Baujahr", selection: $ui.macYear) {
                        Text("Alle").tag(0)
                        ForEach(Array(Set(model.models.map(\.year))).sorted(by: >), id: \.self) { Text(String($0)).tag($0) }
                    }.frame(width: 135)
                }
                serialInfo
                HStack {
                    Text("\(visibleMacs.count) Modelle").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !model.modelQuery.isEmpty || ui.macCategory != "Alle" || ui.macYear != 0 {
                        Button("Filter zurücksetzen") { model.modelQuery = ""; ui.macCategory = "Alle"; ui.macYear = 0 }.font(.caption)
                    }
                }
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(visibleMacs) { mac in
                        MacModelCard(mac: mac, detected: model.detectedMacID == mac.id) {
                            model.selectedMac = mac.id; model.query = ""; model.section = "download"
                        }
                    }
                    if visibleMacs.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.largeTitle)
                            Text("Kein passender Mac gefunden").font(.headline)
                            Text("Suche nach Modellname, Modellkennung (z. B. MacBookAir10,1) oder Modellnummer (z. B. A2337).").foregroundStyle(.secondary)
                        }.padding(32).frame(maxWidth: .infinity)
                    }
                }
            }
            Text("Kompatibilität laut gespeicherter Modelldatenbank · keine Live-Auskunft von Apple")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var usb: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading(String(localized: "Ein Stick. Ein neuer Start."), String(localized: "Erstelle ein bootfähiges Installationsmedium mit Apples createinstallmedia."))
            VStack(alignment: .leading, spacing: 14) {
                    StepTitle(number: 1, title: String(localized: "Installer auswählen"), done: !model.selectedInstaller.isEmpty)
                    Picker("Installer", selection: $model.selectedInstaller) {
                        Text("Bitte auswählen").tag("")
                        ForEach(model.localInstallers, id: \.self) { Text(URL(fileURLWithPath: $0).lastPathComponent).tag($0) }
                    }
                    Button("Andere Installer-App auswählen …") { model.chooseInstaller() }
                    Text(model.selectedInstaller.isEmpty ? String(localized: "Lade zuerst einen macOS-Installer herunter.") : model.selectedInstaller)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).card().disabled(model.busy)
            VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        StepTitle(number: 2, title: String(localized: "USB-Ziel auswählen"), done: model.disk != nil)
                        Spacer()
                        Button("Aktualisieren") { Task { await model.scanDisks() } }.disabled(model.scanning || model.busy)
                    }
                    if model.scanning { ProgressView("USB-Laufwerke suchen …") }
                    Picker("USB-Laufwerk", selection: $model.selectedDisk) {
                        Text("Bitte auswählen").tag("")
                        ForEach(model.disks) { Text("\($0.name) · \(String(format: "%.1f", $0.bytes / 1e9)) GB · \($0.identifier)").tag($0.id) }
                    }.disabled(model.busy)
                    Label("Das ausgewählte Volume wird gelöscht. Interne Laufwerke sind ausgeschlossen.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.subheadline)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
            HStack(alignment: .center, spacing: 16) {
                StepTitle(number: 3, title: String(localized: "Erstellen"))
                Spacer()
                Button("USB-Installer erstellen", systemImage: "externaldrive.badge.plus") { ui.confirmErase = true }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.canFlash)
            }.padding(18).card(tint: model.canFlash ? .accentColor : nil)
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "power", color: .secondary)
                Text("Apple Silicon: Beim Einschalten die Ein-/Aus-Taste gedrückt halten.\nIntel: Beim Einschalten die Wahltaste (⌥) gedrückt halten.")
                    .font(.subheadline).foregroundStyle(.secondary).lineSpacing(6)
            }
            Spacer(minLength: 0)
        }.task { await model.scanDisks() }
    }
    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardTitle(model.activeTitle, symbol: model.flashing ? "externaldrive" : "arrow.down.circle.fill")
                Spacer()
                if model.busy && model.canCancelDownload { Button("Abbrechen", role: .destructive) { model.cancel() } }
                if model.waitingForTerminal {
                    Button("Abbrechen", role: .destructive) { ui.confirmCancelUSB = true }
                        .disabled(model.cancelRequestedAt != nil)
                }
                if let pct = model.progress { Text(String(format: "%.1f %%", pct)).monospacedDigit().foregroundStyle(.blue) }
            }
            if let pct = model.progress { ProgressView(value: pct, total: 100) }
            else if model.busy { ProgressView().progressViewStyle(.linear) }
            HStack {
                Text(model.status).font(.subheadline)
                Spacer()
                if model.total > 0 {
                    Text((model.amount.map { String(format: "≈ %.2f", $0 / 1e9) } ?? "—") + String(format: " / %.2f GB", model.total / 1e9)).monospacedDigit()
                }
            }.font(.caption)
            if !model.flashing && model.total > 0 {
                Text("≈ GB-Schätzung aus Apples Fortschritt; Vorbereitung kann Entpacken enthalten.").font(.caption2).foregroundStyle(.secondary)
            }
            if !model.completedPath.isEmpty {
                HStack {
                    Button("Im Finder zeigen") { NSWorkspace.shared.selectFile(model.completedPath, inFileViewerRootedAtPath: "") }
                    Button("USB erstellen") { model.section = "usb" }
                }
            }
            DisclosureGroup("Protokoll", isExpanded: $ui.details) {
                ScrollView { Text(model.log.isEmpty ? String(localized: "Noch keine Ausgabe.") : model.log).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 110)
            }.font(.caption)
        }.padding(18).card(tint: .accentColor)
    }
}

/// Original release artwork, packaged with the app for offline use.
struct InstallerArtwork: View {
    let title: String
    private var artwork: NSImage? {
        // Longer names must precede their suffixes (High Sierra/Sierra, Mountain Lion/Lion).
        let releases = [
            ("Golden Gate", "golden_gate"), ("Tahoe", "tahoe"),
            ("Sequoia", "sequoia"), ("Sonoma", "sonoma"),
            ("Ventura", "ventura"), ("Monterey", "monterey"),
            ("Big Sur", "big_sur"), ("Catalina", "catalina"),
            ("Mojave", "mojave"), ("High Sierra", "high_sierra"),
            ("Sierra", "sierra"), ("El Capitan", "el_capitan"),
            ("Yosemite", "yosemite"), ("Mavericks", "mavericks"),
            ("Mountain Lion", "mountain_lion"), ("Lion", "lion")
        ]
        let name = releases.first { title.localizedCaseInsensitiveContains($0.0) }?.1 ?? "macos_generic"
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "InstallerIcons") else { return nil }
        return NSImage(contentsOf: url)
    }
    var body: some View {
        Group {
            if let artwork {
                Image(nsImage: artwork).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "macwindow.badge.plus").resizable().scaledToFit().foregroundStyle(.blue).padding(10)
            }
        }.accessibilityLabel("\(title) Installer-Symbol")
    }
}

struct MacModelCard: View {
    let mac: MacModel
    let detected: Bool
    let select: () -> Void
    private var hardwareImage: NSImage? {
        guard let url = Bundle.module.url(forResource: mac.hw_icon, withExtension: nil, subdirectory: "Hardware") else { return nil }
        return NSImage(contentsOf: url)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                Group {
                    if let image = hardwareImage {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: mac.category.contains("Book") ? "laptopcomputer" : "desktopcomputer").resizable().scaledToFit().padding(12)
                    }
                }.frame(width: 76, height: 64).accessibilityLabel(mac.category)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(mac.category).font(.title3.bold())
                        Text(String(mac.year)).font(.subheadline.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.secondary.opacity(0.12), in: Capsule())
                        if detected { Label("Dieser Mac", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    }
                    Text(mac.name.replacingOccurrences(of: mac.category + " ", with: "")).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(mac.arch).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("NEUESTE VERSION IN DER DATENBANK").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(mac.supported_versions.first.map { "macOS " + $0 } ?? mac.max_macos).font(.headline).foregroundStyle(.blue)
                }
                Spacer()
                Button("Passende Installer", systemImage: "arrow.right") { select() }.buttonStyle(.bordered)
            }
            DisclosureGroup("Weitere Versionen & Modelldetails") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Unterstützt: ") + mac.supported_versions.joined(separator: ", "))
                    Text("Prozessor: " + mac.cpu)
                    Text("Modellkennung: " + mac.identifiers.joined(separator: ", ")).textSelection(.enabled)
                    if let numbers = mac.model_numbers, !numbers.isEmpty {
                        Text("Modellnummer: " + numbers.joined(separator: ", ")).textSelection(.enabled)
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(18).card()
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(detected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1))
    }
}
