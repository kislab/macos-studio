import SwiftUI
import AppKit
import StudioCore

@MainActor final class StartupState: ObservableObject {
    @Published var starting = true
    @Published var phase = String(localized: "Prüfe auf Updates …")
    /// 0 update check, 1 catalog, 2 ready – drives the steps on the start screen.
    @Published var step = 0
    @Published var showChanges = false
    var started = false
}

struct MacOSStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = StudioModel()
    @StateObject private var updates = AppUpdates()
    @StateObject private var startup = StartupState()
    @AppStorage(AppSettings.menuBarKey) private var showMenuBar = true
    var body: some Scene {
        WindowGroup("OS Studio", id: "main") {
            Group {
                if startup.starting {
                    SplashView(startup: startup, updates: updates).transition(.opacity)
                } else {
                    StudioView(updates: updates, model: model).transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.45), value: startup.starting)
            .overlay(alignment: .bottomTrailing) { LicenseMark() }
            .background(MainWindowOpener())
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
                    Notifier.shared.setUp(model)
                    PrintBooking.shared.start()
                    RemoteStatus.shared.start()
                    WorkshopStore.shared.startRequestTimer()
                    FirmwareShare.shared.start()
                    updates.isBusy = { model.busy || model.loading || model.scanning || model.localScanning || MaintenanceStore.shared.working }
                    // Update first: if there is a newer version it is loaded and installed right here,
                    // and OS Studio restarts before anything else happens.
                    await updates.checkOnLaunch()
                    let checkDeadline = Date().addingTimeInterval(15)
                    var loadDeadline: Date?
                    while updates.launchActive {
                        if updates.launchUpdate == nil {
                            if Date() > checkDeadline { updates.skipLaunchUpdate() }
                        } else if updates.launchUpdate?.stage != .installing {
                            loadDeadline = loadDeadline ?? Date().addingTimeInterval(300)
                            if let loadDeadline, Date() > loadDeadline { updates.skipLaunchUpdate() }
                        }
                        do { try await Task.sleep(nanoseconds: 100_000_000) }
                        catch { break }
                    }
                    startup.step = 1
                    startup.phase = String(localized: "Lade Katalog …")
                    await model.loadCatalog()
                    Task { await model.refreshDevices() }        // new iPhones/iPads/Macs, at most once a day, in the background
                    Task { await model.scanLocal() }             // so other Macs see this Mac's installers right away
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
                Button("OS Studio Website") { NSWorkspace.shared.open(AppLinks.website) }
                Button("Kurzanleitung (PDF)") {
                    if let url = Bundle.module.url(forResource: "Kurzanleitung", withExtension: "pdf") { NSWorkspace.shared.open(url) }
                }
                Button("Feedback senden …") { StudioView.sendFeedback() }
                Button("Diagnose exportieren …") { model.exportDiagnostics() }
            }
        }
        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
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
    /// With the menu bar symbol on, closing the window keeps OS Studio (and a running task) going in the menu bar.
    private var keepsRunning: Bool { UserDefaults.standard.object(forKey: AppSettings.menuBarKey) as? Bool ?? true }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        keepsRunning || applicationShouldTerminate(NSApp) == .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !keepsRunning }
    /// Click on the Dock icon while OS Studio only runs in the menu bar: bring the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { return true }
        MainWindow.show()
        return false
    }
}

/// Shows the main window again, from the Dock icon or the menu bar.
@MainActor enum MainWindow {
    static var open: OpenWindowAction?
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let open {
            open(id: "main")
        }
    }
}

/// Remembers SwiftUI's openWindow so the app delegate can open a new main window.
struct MainWindowOpener: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Color.clear.frame(width: 0, height: 0).onAppear { MainWindow.open = openWindow } }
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
    @StateObject private var firmware = FirmwareStore.shared
    @StateObject private var flasher = FlasherStore.shared
    @StateObject private var photos = DevicePhotoStore()
    @StateObject private var monitor = DeviceMonitor.shared
    @ObservedObject private var share = FirmwareShare.shared
    @ObservedObject private var chromeExtensions = ChromeExtensionStore.shared
    @ObservedObject private var workshop = WorkshopStore.shared
    /// Name of the dock symbol under the pointer; nil shows the open page's name.
    @State private var dockHover: String?
    /// Lets the highlighted symbol flow from one page to the next like liquid (macOS 26+).
    @Namespace private var dockGlass
    var body: some View {
        ZStack(alignment: .bottom) {
            detail
            VStack(spacing: 8) {
                dockLabel
                dock
            }
            .padding(.bottom, 14)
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
    private var detail: some View {
        VStack(alignment: .leading, spacing: 20) {
            if model.section == "home" { HomeView(model: model, updates: updates, monitor: monitor, open: go) }
            else if model.section == "download" { downloader }
            else if model.section == "local" { localLibrary }
            else if model.section == "compatibility" { compatibility }
            else if model.section == "firmware" { FirmwareView(store: firmware, flasher: flasher, studio: model, photos: photos) }
            else if model.section == "extras" { ExtrasView(monitor: monitor, photos: photos, openDevice: { firmware.section = .device; model.section = "firmware" },
                                                               refreshDevices: { Task { await flasher.refresh() } }, tab: $ui.extrasTab) }
            else if model.section == "workshop" { WorkshopView(monitor: monitor) }
            else if model.section == "history" { HistoryView() }
            else if model.section == "macHealth" { MacHealthView() }
            else if model.section == "settings" { SettingsView(updates: updates, model: model, firmware: firmware, photos: photos, discovery: model.discovery) }
            else { usb }
            if !model.activeTitle.isEmpty { activity }
        }
        .padding(.horizontal, 28).padding(.top, 28)
        .dockRoom(96)   // room for the dock and its label; lists still scroll underneath the glass
        .background(Color(nsColor: .windowBackgroundColor))
    }
    /// Floating dock at the bottom: one symbol per page, name on hover, groups split by thin lines.
    private var dock: some View {
        LiquidGlassGroup(spacing: 10) { dockRow }
            .animation(.smooth(duration: 0.38), value: currentPageTitle)
    }
    private var dockRow: some View {
        HStack(spacing: 2) {
            dockItem(.home, String(localized: "Übersicht"), "house")
            dockDivider
            dockItem(.download, String(localized: "Installer laden"), "arrow.down.circle", count: model.installers.isEmpty ? nil : model.filteredInstallers.count)
            dockItem(.local, String(localized: "Installer lokal"), "internaldrive", count: model.localItems.isEmpty ? nil : model.localItems.count)
            dockItem(.findMac, String(localized: "Mac suchen"), "laptopcomputer")
            dockItem(.usb, String(localized: "USB erstellen"), "externaldrive")
            dockItem(.macHealth, String(localized: "Mac-Zustand"), "heart.text.square")
            dockDivider
            dockItem(.device, String(localized: "Gerät"), "iphone", badge: deviceBadge)
            dockItem(.firmware, String(localized: "Firmware laden"), "arrow.down.app")
            dockItem(.flasher, String(localized: "Flasher (IPSW)"), "bolt")
            dockDivider
            dockItem(.modes, String(localized: "DFU & Wiederherstellung"), "bolt.horizontal.circle")
            dockItem(.tweaks, "MacTweaks", "wrench.and.screwdriver")
            dockItem(.chrome, String(localized: "Chrome-Erweiterungen"), "puzzlepiece.extension",
                     badge: chromeExtensions.unseenUpdates.isEmpty ? nil : (String(localized: "Neu"), .orange))
            dockItem(.workshop, String(localized: "Werkstatt"), "shippingbox", badge: workshopBadge)
            dockItem(.history, String(localized: "Verlauf"), "clock.arrow.circlepath")
            dockDivider
            if let version = updates.availableVersion {
                DockButton(title: String(localized: "Update auf \(version) installieren"), symbol: "arrow.down.circle.fill", active: false,
                           badge: ("●", .blue), glass: dockGlass, onHover: hover) { updates.check() }
                    .disabled(!updates.canCheck || model.busy || model.loading || model.scanning || model.localScanning)
            }
            dockItem(.settings, String(localized: "Einstellungen"), "gearshape")
            DockButton(title: String(localized: "Feedback senden …"), symbol: "envelope", active: false, glass: dockGlass, onHover: hover) { Self.sendFeedback() }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .liquidGlass(cornerRadius: 24)
    }
    /// Where you are: the open page's name, or the name of the symbol under the pointer.
    private var dockLabel: some View {
        Text(verbatim: dockHover ?? currentPageTitle)
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.white)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.15)))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            .animation(.easeOut(duration: 0.12), value: dockHover)
            .allowsHitTesting(false)
    }
    private var dockPages: [(Destination, String)] {
        [(.home, String(localized: "Übersicht")), (.download, String(localized: "Installer laden")), (.local, String(localized: "Installer lokal")),
         (.findMac, String(localized: "Mac suchen")), (.usb, String(localized: "USB erstellen")), (.macHealth, String(localized: "Mac-Zustand")),
         (.device, String(localized: "Gerät")), (.firmware, String(localized: "Firmware laden")), (.flasher, String(localized: "Flasher (IPSW)")),
         (.modes, String(localized: "DFU & Wiederherstellung")), (.tweaks, "MacTweaks"), (.chrome, String(localized: "Chrome-Erweiterungen")),
         (.workshop, String(localized: "Werkstatt")), (.history, String(localized: "Verlauf")), (.settings, String(localized: "Einstellungen"))]
    }
    private var currentPageTitle: String { dockPages.first { isActive($0.0) }?.1 ?? "OS Studio" }
    private var dockDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 28).padding(.horizontal, 5)
    }
    private func hover(_ title: String, _ inside: Bool) {
        if inside { dockHover = title } else if dockHover == title { dockHover = nil }
    }
    private func dockItem(_ target: Destination, _ title: String, _ symbol: String, count: Int? = nil, badge: (String, Color)? = nil) -> some View {
        DockButton(title: title, symbol: symbol, active: isActive(target), count: count, badge: badge, glass: dockGlass, onHover: hover) { go(target) }
    }
    /// Opens a page: from the dock, the home page or other buttons.
    private func go(_ target: Destination) {
        switch target {
        case .home: model.section = "home"
        case .download: model.section = "download"
        case .local: model.section = "local"
        case .findMac: model.section = "compatibility"
        case .usb: model.section = "usb"
        case .macHealth: model.section = "macHealth"
        case .device: firmware.section = .device; model.section = "firmware"
        case .firmware: firmware.section = .download; model.section = "firmware"
        case .flasher: firmware.section = .flasher; model.section = "firmware"
        case .modes: if ui.extrasTab > 1 { ui.extrasTab = 0 }; model.section = "extras"
        case .tweaks: ui.extrasTab = 2; model.section = "extras"
        case .chrome: ui.extrasTab = 3; model.section = "extras"
        case .workshop: model.section = "workshop"
        case .history: model.section = "history"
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
        case .macHealth: model.section == "macHealth"
        case .device: model.section == "firmware" && firmware.section == .device
        case .firmware: model.section == "firmware" && firmware.section == .download
        case .flasher: model.section == "firmware" && firmware.section == .flasher
        case .modes: model.section == "extras" && ui.extrasTab <= 1
        case .tweaks: model.section == "extras" && ui.extrasTab == 2
        case .chrome: model.section == "extras" && ui.extrasTab == 3
        case .workshop: model.section == "workshop"
        case .history: model.section == "history"
        case .settings: model.section == "settings"
        }
    }
    /// Overdue loaners (red) or parts running low (orange) on "Werkstatt".
    private var workshopBadge: (String, Color)? {
        if !workshop.incomingOpen.isEmpty { return ("\(workshop.incomingOpen.count)", .blue) }
        if !workshop.overdueLoaners.isEmpty { return ("\(workshop.overdueLoaners.count)", .red) }
        if !workshop.lowParts.isEmpty { return ("\(workshop.lowParts.count)", .orange) }
        return nil
    }
    /// Mode of a plugged-in iPhone/iPad, shown next to "Gerät".
    private var deviceBadge: (String, Color)? {
        if monitor.usbDevices.contains(where: { $0.mode == .dfu }) { return ("DFU", .purple) }
        if monitor.usbDevices.contains(where: { $0.mode == .recovery }) { return (String(localized: "Wiederh."), .orange) }
        if !monitor.devices.isEmpty { return ("●", .green) }
        return nil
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
            HStack(alignment: .top) {
                heading(String(localized: "Installer lokal"), String(localized: "Deine macOS-Installer auf diesem Mac – öffnen, für USB verwenden oder entfernen."))
                Spacer()
                Button("Suchordner merken …") { model.chooseSearchFolder() }
                Button("Aktualisieren", systemImage: "arrow.clockwise") { Task { await model.scanLocal(); await share.refreshLists() } }
                    .disabled(model.localScanning || model.busy)
            }
            StorageBar(installerBytes: model.localItems.compactMap(\.bytes).reduce(0, +))
            if model.localScanning { ProgressView("Installer und Größen werden ermittelt …") }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                    ForEach(model.localItems) { item in localCard(item) }
                    if share.enabled {
                        ForEach(share.networkInstallers(excluding: Set(model.localItems.map { URL(fileURLWithPath: $0.path).lastPathComponent })), id: \.entry.name) { found in
                            networkCard(found.entry, peer: found.peer)
                        }
                    }
                    Button { model.chooseInstaller() } label: {
                        VStack(spacing: 10) {
                            IconTile(symbol: "plus", color: .secondary, size: 46)
                            Text("Installer hinzufügen").font(.headline)
                            Text("Eine vorhandene Installer-App auswählen").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: 250)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                        .contentShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain).disabled(model.busy || model.localScanning)
                }
            }
            if !model.localNotice.isEmpty { Text(model.localNotice).font(.callout).foregroundStyle(.secondary) }
            Text("Suche in Programme und deinen gemerkten Ordnern. Löschen verschiebt nur die Installer-App in den Papierkorb und ist während eines Vorgangs gesperrt.")
                .font(.caption).foregroundStyle(.secondary)
            networkFooter
        }
        .task { await share.checkFirewall(); await model.scanLocal(); await share.refreshLists() }
        .task {
            // Other Macs may finish or remove an installer at any time: ask again every 15 seconds.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                await share.refreshLists()
            }
        }
    }
    /// Sharing state under the installer gallery.
    @ViewBuilder private var networkFooter: some View {
        if share.enabled {
            let macs = share.peers.map { peer -> String in
                switch peer.reachable {
                case false: String(localized: "\(peer.name) (nicht erreichbar)")
                case true: String(localized: "\(peer.name) (\(peer.installers.count) Installer)")
                default: peer.name
                }
            }
            Label(macs.isEmpty
                  ? String(localized: "Fertige Installer werden im Netzwerk geteilt. Noch kein anderer Mac mit OS Studio gefunden.")
                  : String(localized: "Fertige Installer werden im Netzwerk geteilt. Andere Macs mit OS Studio: \(macs.joined(separator: ", "))."),
                  systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption).foregroundStyle(.secondary)
            if share.localNetworkDenied {
                HStack(spacing: 8) {
                    Label("Dieser Mac: macOS erlaubt OS Studio keinen Zugriff auf das lokale Netzwerk. Unter Datenschutz & Sicherheit › Lokales Netzwerk „OS Studio“ einschalten.",
                          systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    Button("Öffnen") { openSettings("com.apple.preference.security?Privacy_LocalNetwork") }.controlSize(.small)
                }
            } else if share.peers.contains(where: { $0.reachable == false }) {
                Label("„Nicht erreichbar“: Auf dem anderen Mac OS Studio auf die neueste Version bringen und dort unter „Installer lokal“ nachsehen – meist blockiert dort die Firewall oder die Freigabe „Lokales Netzwerk“ fehlt.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if share.firewallBlocks {
                HStack(spacing: 8) {
                    Label("Dieser Mac: Die Firewall blockiert eingehende Verbindungen für OS Studio – andere Macs können nichts von hier holen. Unter Netzwerk › Firewall › Optionen „OS Studio“ auf „Eingehende Verbindungen erlauben“ stellen.",
                          systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    Button("Öffnen") { openSettings("com.apple.Network-Settings.extension?Firewall") }.controlSize(.small)
                }
            }
        } else {
            Label("Teilen im Netzwerk ist ausgeschaltet (Einstellungen).", systemImage: "antenna.radiowaves.left.and.right.slash")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
    }
    /// An installer that only another Mac in the network has: fetch it from there instead of from Apple.
    private func networkCard(_ entry: FirmwareShareProtocol.InstallerEntry, peer: FirmwareShare.Peer) -> some View {
        let title = entry.name.replacingOccurrences(of: "Install ", with: "").replacingOccurrences(of: ".app", with: "")
        let transfer = share.installerTransfer?.name == entry.name ? share.installerTransfer : nil
        return VStack(alignment: .leading, spacing: 0) {
            InstallerArtwork(title: entry.name).frame(width: 84, height: 84).opacity(0.85)
                .frame(maxWidth: .infinity).frame(height: 118)
                .background(LinearGradient(colors: [Color.teal.opacity(0.24), Color.blue.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(alignment: .leading, spacing: 6) {
                StatusBadge(text: String(localized: "Im Netzwerk"), color: .teal)
                Text(verbatim: title).font(.headline).lineLimit(1).help(entry.name)
                Text(String(format: "%.1f GB", Double(entry.size) / 1e9)).font(.callout).foregroundStyle(.secondary)
                Label(String(localized: "auf „\(peer.name)“"), systemImage: "desktopcomputer").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let transfer {
                    ProgressView(value: Double(transfer.received), total: Double(max(transfer.total, 1)))
                    HStack {
                        Text(verbatim: transfer.phase).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Abbrechen") { share.cancelInstallerTransfer() }.controlSize(.small)
                    }
                } else {
                    Button("Übernehmen", systemImage: "arrow.down.circle") {
                        Task { await share.fetchInstaller(entry, from: peer, model: model) }
                    }
                    .buttonStyle(.borderedProminent).tint(.teal).disabled(model.busy || share.installerTransfer != nil)
                    .help(String(localized: "Holt den Installer über das lokale Netzwerk von „\(peer.name)“ statt von Apple und prüft danach Apples Signatur."))
                    .padding(.top, 4)
                }
            }.padding(14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .card()
    }
    /// Gallery card: large artwork, ready/incomplete status, size, folder and the actions.
    private func localCard(_ item: LocalInstaller) -> some View {
        let folder = (URL(fileURLWithPath: item.path).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return VStack(alignment: .leading, spacing: 0) {
            InstallerArtwork(title: item.name).frame(width: 84, height: 84)
                .frame(maxWidth: .infinity).frame(height: 118)
                .background(LinearGradient(colors: [Color.accentColor.opacity(0.22), Color.purple.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(alignment: .leading, spacing: 6) {
                if let issue = item.preparationIssue {
                    StatusBadge(text: String(localized: "Unvollständig"), color: .orange).help(issue)
                } else {
                    StatusBadge(text: String(localized: "Bereit für USB"), color: .green)
                }
                Text(item.name.replacingOccurrences(of: "Install ", with: "").replacingOccurrences(of: ".app", with: ""))
                    .font(.headline).lineLimit(1).help(item.name)
                Text(item.bytes.map { String(format: "%.1f GB", Double($0) / 1e9) } ?? String(localized: "Größe nicht vollständig lesbar"))
                    .font(.callout).foregroundStyle(.secondary)
                Label(folder, systemImage: "folder").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.path)
                if let upload = share.upload(ofInstaller: URL(fileURLWithPath: item.path).lastPathComponent) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Label(String(localized: "Wird an „\(upload.client)“ übertragen"), systemImage: "arrow.up.circle.fill")
                                .font(.caption.weight(.semibold)).foregroundStyle(.teal).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(verbatim: "\(Int(upload.percent)) %").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        ProgressView(value: upload.percent, total: 100).tint(.teal)
                    }
                } else if share.enabled && share.offered.contains(item.path) {
                    Label("Im Netzwerk geteilt", systemImage: "antenna.radiowaves.left.and.right").font(.caption).foregroundStyle(.teal)
                        .help(String(localized: "Andere Macs mit OS Studio im selben Netzwerk können diesen Installer übernehmen."))
                }
                HStack(spacing: 6) {
                    Button("Für USB", systemImage: "externaldrive") { model.selectedInstaller = item.path; model.section = "usb" }
                        .buttonStyle(.borderedProminent).disabled(model.busy || item.preparationIssue != nil)
                    Button("Prüfen") { Task { await model.verifyLocal(item) } }
                        .disabled(model.busy || model.verifyingLocal || model.localScanning)
                        .help("Prüft, ob die Installationsdaten vollständig sind.")
                    Spacer(minLength: 0)
                    Button { NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: "") } label: { Image(systemName: "folder") }
                        .help("Im Finder zeigen")
                    Button(role: .destructive) { ui.trashTarget = item; ui.confirmTrash = true } label: { Image(systemName: "trash") }
                        .disabled(model.busy || model.localScanning).help("In den Papierkorb …")
                }.padding(.top, 4)
            }.padding(14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .card()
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
    private var macCategories: [String] { Array(Set(model.models.map(\.category))).sorted() }
    private var compatibility: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(String(localized: "Mac suchen"), String(localized: "Welches macOS passt auf welchen Mac?"))
            VStack(alignment: .leading, spacing: 12) {
                SearchField(prompt: String(localized: "Seriennummer, Modellnummer (z. B. A2337) oder Name …"), text: $model.modelQuery)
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
                ScrollView(.horizontal, showsIndicators: false) {
                    FilterChips(options: [String(localized: "Alle")] + macCategories,
                                selection: Binding(get: { (macCategories.firstIndex(of: ui.macCategory) ?? -1) + 1 },
                                                   set: { ui.macCategory = $0 == 0 ? "Alle" : macCategories[$0 - 1] }))
                }
                HStack(spacing: 10) {
                    Picker("Baujahr", selection: $ui.macYear) {
                        Text("Alle").tag(0)
                        ForEach(Array(Set(model.models.map(\.year))).sorted(by: >), id: \.self) { Text(String($0)).tag($0) }
                    }.fixedSize()
                    Spacer()
                    if model.detectingMac { ProgressView().controlSize(.small) }
                    Button("Diesen Mac erkennen", systemImage: "laptopcomputer") {
                        ui.macCategory = "Alle"; ui.macYear = 0
                        Task { await model.detectMac() }
                    }.buttonStyle(.borderedProminent).disabled(model.detectingMac)
                }
                serialInfo
            }
            .padding(18)
            .background(RadialGradient(colors: [Color.accentColor.opacity(0.16), .clear], center: .topTrailing, startRadius: 0, endRadius: 420),
                        in: RoundedRectangle(cornerRadius: 14))
            .card()
            HStack {
                Text("\(visibleMacs.count) Modelle").font(.caption.weight(.bold)).foregroundStyle(.secondary).textCase(.uppercase)
                if !model.modelQuery.isEmpty || ui.macCategory != "Alle" || ui.macYear != 0 {
                    Button("Filter zurücksetzen") { model.modelQuery = ""; ui.macCategory = "Alle"; ui.macYear = 0 }.font(.caption).buttonStyle(.link)
                }
                Spacer()
                Text("Grün = unterstützte macOS-Versionen").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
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
        let installerDone = !model.selectedInstaller.isEmpty
        let diskDone = model.disk != nil
        let installerBytes = model.localItems.first { $0.path == model.selectedInstaller }?.bytes.map(Double.init)
        return VStack(alignment: .leading, spacing: 18) {
            heading(String(localized: "USB erstellen"), String(localized: "Installer wählen, Stick wählen, fertig."))
            HStack(alignment: .top, spacing: 10) {
                // 1 Installer
                VStack(alignment: .leading, spacing: 12) {
                    stepBadge(1, String(localized: "Installer"), done: installerDone, active: !installerDone)
                    Group {
                        if installerDone { InstallerArtwork(title: URL(fileURLWithPath: model.selectedInstaller).lastPathComponent).frame(width: 76, height: 76) }
                        else { Image(systemName: "macwindow").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 104)
                    .background(LinearGradient(colors: [Color.orange.opacity(0.22), Color.pink.opacity(0.16), Color.purple.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 12))
                    Picker("Installer", selection: $model.selectedInstaller) {
                        Text("Bitte auswählen").tag("")
                        ForEach(model.localInstallers, id: \.self) { Text(URL(fileURLWithPath: $0).lastPathComponent).tag($0) }
                    }.labelsHidden()
                    Text(installerDone ? ((model.selectedInstaller as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath + (installerBytes.map { String(format: " · %.1f GB", $0 / 1e9) } ?? "")
                                       : String(localized: "Lade zuerst einen macOS-Installer herunter."))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Andere Installer-App …") { model.chooseInstaller() }
                    Spacer(minLength: 0)
                }
                .padding(16).frame(maxWidth: .infinity, minHeight: 340, alignment: .topLeading)
                .card(tint: installerDone ? .green : .accentColor).disabled(model.busy)
                stepArrow
                // 2 Stick
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        stepBadge(2, String(localized: "Stick"), done: diskDone, active: installerDone && !diskDone)
                        Spacer()
                        if model.scanning { ProgressView().controlSize(.small) }
                        Button { Task { await model.scanDisks() } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).help("USB-Laufwerke neu suchen").disabled(model.scanning || model.busy)
                    }
                    Image(systemName: "externaldrive.fill").font(.system(size: 40)).foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity).frame(height: 104)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    Picker("USB-Laufwerk", selection: $model.selectedDisk) {
                        Text("Bitte auswählen").tag("")
                        ForEach(model.disks) { Text("\($0.name) · \(String(format: "%.1f", $0.bytes / 1e9)) GB").tag($0.id) }
                    }.labelsHidden().disabled(model.busy)
                    if let disk = model.disk {
                        let need = installerBytes ?? 0
                        ProgressView(value: min(need, disk.bytes), total: max(disk.bytes, 1)).tint(need > disk.bytes ? .red : .accentColor)
                        Text(need > 0 ? (need <= disk.bytes ? String(localized: "Installer braucht \(String(format: "%.0f", need / 1e9)) GB · passt") : String(localized: "Stick zu klein für diesen Installer"))
                             : "\(disk.identifier) · \(String(format: "%.1f", disk.bytes / 1e9)) GB")
                            .font(.caption).foregroundStyle(need > disk.bytes ? .red : .secondary)
                    }
                    Label("Der Stick wird vollständig gelöscht. Interne Laufwerke sind ausgeschlossen.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer(minLength: 0)
                }
                .padding(16).frame(maxWidth: .infinity, minHeight: 340, alignment: .topLeading)
                .card(tint: diskDone ? .green : installerDone ? .accentColor : nil)
                stepArrow
                // 3 Erstellen
                VStack(spacing: 12) {
                    stepBadge(3, String(localized: "Erstellen"), done: false, active: model.canFlash).frame(maxWidth: .infinity, alignment: .leading)
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 10)
                        Circle().trim(from: 0, to: model.flashing ? min(1, (model.progress ?? 0) / 100) : 0)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
                        Text(model.flashing ? (model.progress.map { "\(Int($0.rounded())) %" } ?? "…") : "0 %").font(.title2.bold()).monospacedDigit()
                    }
                    .frame(width: 104, height: 104)
                    Button("Stick erstellen", systemImage: "externaldrive.badge.plus") { ui.confirmErase = true }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.canFlash)
                    Text("Dauert etwa 15 Minuten. Im Terminal das Mac-Passwort eingeben.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Spacer(minLength: 0)
                }
                .padding(16).frame(maxWidth: .infinity, minHeight: 340, alignment: .top)
                .card()
            }
            HStack(alignment: .center, spacing: 12) {
                IconTile(symbol: "power", color: .secondary)
                Text("Vom Stick starten: **Apple Silicon** – Ein/Aus-Taste beim Einschalten gedrückt halten · **Intel** – Wahltaste (⌥) beim Einschalten gedrückt halten.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
            Spacer(minLength: 0)
        }.task { await model.scanDisks() }
    }
    private var stepArrow: some View {
        Image(systemName: "chevron.right").font(.title3.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 160)
    }
    private func stepBadge(_ number: Int, _ title: String, done: Bool, active: Bool) -> some View {
        StatusBadge(text: done ? "\(number) · " + String(localized: "Erledigt") : "\(number) · \(title)", color: done ? .green : active ? .blue : .secondary)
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
    @State private var details = false
    /// macOS releases in order, with the number shown on the timeline.
    static let releases: [(number: String, name: String)] = [
        ("10.10", "Yosemite"), ("10.11", "El Capitan"), ("10.12", "Sierra"), ("10.13", "High Sierra"), ("10.14", "Mojave"),
        ("10.15", "Catalina"), ("11", "Big Sur"), ("12", "Monterey"), ("13", "Ventura"), ("14", "Sonoma"), ("15", "Sequoia"),
        ("26", "Tahoe"), ("27", "Golden Gate"),
    ]
    private var hardwareImage: NSImage? {
        guard let url = Bundle.module.url(forResource: mac.hw_icon, withExtension: nil, subdirectory: "Hardware") else { return nil }
        return NSImage(contentsOf: url)
    }
    private var newest: String {
        guard let name = mac.supported_versions.first else { return mac.max_macos }
        let number = Self.releases.first { $0.name == name }?.number
        return "macOS " + [number, name].compactMap { $0 }.joined(separator: " ")
    }
    var body: some View {
        HStack(spacing: 16) {
            Group {
                if let image = hardwareImage {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: mac.category.contains("Book") ? "laptopcomputer" : "desktopcomputer").resizable().scaledToFit().padding(10)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 64, height: 52).accessibilityLabel(mac.category)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(mac.category).font(.headline)
                    Text(String(mac.year)).font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.secondary.opacity(0.14), in: Capsule())
                    if detected { StatusBadge(text: String(localized: "Dieser Mac"), color: .green) }
                }
                Text(mac.name.replacingOccurrences(of: mac.category + " ", with: "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(mac.name)
                Text(mac.arch).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .frame(width: 200, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(Self.releases, id: \.name) { release in
                    let on = mac.supported_versions.contains(release.name)
                    VStack(spacing: 3) {
                        Capsule().fill(on ? Color.green : Color.secondary.opacity(0.2)).frame(height: 7)
                        Text(release.number).font(.system(size: 9, weight: on ? .semibold : .regular)).foregroundStyle(on ? .primary : .secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .help("macOS \(release.name)")
                }
            }
            .frame(minWidth: 150, maxWidth: .infinity)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Neuestes").font(.caption2).foregroundStyle(.secondary)
                Text(newest).font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(width: 130, alignment: .trailing)
            Button { details.toggle() } label: { Image(systemName: "info.circle") }.buttonStyle(.borderless)
                .help("Modelldetails")
                .popover(isPresented: $details, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(mac.name).font(.headline)
                        Text(String(localized: "Unterstützt: ") + mac.supported_versions.joined(separator: ", "))
                        Text("Prozessor: " + mac.cpu)
                        Text("Modellkennung: " + mac.identifiers.joined(separator: ", ")).textSelection(.enabled)
                        if let numbers = mac.model_numbers, !numbers.isEmpty {
                            Text("Modellnummer: " + numbers.joined(separator: ", ")).textSelection(.enabled)
                        }
                    }.font(.callout).padding(16).frame(width: 360, alignment: .leading)
                }
            Button("Installer", systemImage: "chevron.right") { select() }
                .help("Passende Installer für diesen Mac zeigen")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .card()
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(detected ? Color.green.opacity(0.6) : .clear, lineWidth: 1.5))
    }
}

/// Apple's Liquid Glass on macOS 26 and later; the frosted material before.
private struct LiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}

private extension View {
    /// Keeps content clear of the dock while scrolling content may slide under the glass (macOS 14+).
    @ViewBuilder func dockRoom(_ height: CGFloat) -> some View {
        if #available(macOS 14, *) { self.safeAreaPadding(.bottom, height) } else { self.padding(.bottom, height) }
    }

    /// The dock's body: a floating sheet of Liquid Glass.
    @ViewBuilder func liquidGlass(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            self.glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
    }

    /// Open page: a drop of tinted glass that flows to the next page; hover: a faint glass lens.
    @ViewBuilder func dockHighlight(active: Bool, hovering: Bool, glass: Namespace.ID?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if #available(macOS 26, *), let glass {
            if active {
                self.glassEffect(.regular.tint(.accentColor).interactive(), in: shape).glassEffectID("active", in: glass)
            } else if hovering {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self
            }
        } else {
            self.background(active ? Color.accentColor : Color.primary.opacity(hovering ? 0.08 : 0), in: shape)
        }
    }
}

/// One symbol in the dock: grows a little on hover like the macOS Dock, reports its name for the label above the dock,
/// a dot below when its page is open, and a count or status badge in the corner.
private struct DockButton: View {
    let title: String
    let symbol: String
    let active: Bool
    var count: Int? = nil
    var badge: (String, Color)? = nil
    var glass: Namespace.ID? = nil
    var onHover: (String, Bool) -> Void = { _, _ in }
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.white : Color.accentColor)
                    .frame(width: 38, height: 38)
                    .dockHighlight(active: active, hovering: hovering, glass: glass)
                    .overlay(alignment: .topTrailing) { corner.offset(x: 4, y: -2) }
                Circle().fill(active ? Color.accentColor : .clear).frame(width: 4, height: 4)
            }
            .scaleEffect(hovering ? 1.14 : 1, anchor: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(hovering ? 1 : 0)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .onHover { inside in hovering = inside; onHover(title, inside) }
        .accessibilityLabel(Text(verbatim: title))
    }

    @ViewBuilder private var corner: some View {
        if let badge {
            if badge.0 == "●" { Circle().fill(badge.1).frame(width: 9, height: 9).overlay(Circle().strokeBorder(.background, lineWidth: 1.5)) }
            else {
                Text(verbatim: badge.0).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1).background(badge.1, in: Capsule())
            }
        } else if let count, count > 0 {
            Text(verbatim: count > 99 ? "99+" : "\(count)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1).background(Color(nsColor: .systemGray), in: Capsule())
        }
    }
}
