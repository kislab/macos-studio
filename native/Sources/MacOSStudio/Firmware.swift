import AppKit
import SwiftUI
import StudioCore

/// iPhone & iPad: lists the current IPSW restore images from Apple's device software list and downloads
/// them to ~/Downloads. Download only – nothing is written to a device.
@MainActor final class FirmwareStore: ObservableObject {
    /// One store for the window and the menu bar, so a download keeps its state when the window is closed.
    static let shared = FirmwareStore()
    /// Redraw device names once new devices were learned (DeviceDiscoveryStore).
    private var learnedObserver: NSObjectProtocol?
    init() {
        learnedObserver = NotificationCenter.default.addObserver(forName: .devicesLearned, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }
    @Published var items: [Firmware] = []
    /// "identifier|build" → still signed by Apple (from ipsw.me); empty until loaded or when switched off.
    @Published private(set) var signing: [String: Bool] = [:]
    @Published var checkSigning = UserDefaults.standard.object(forKey: AppSettings.signingKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(checkSigning, forKey: AppSettings.signingKey)
            if checkSigning { Task { await loadSigning() } } else { signing = [:] }
        }
    }
    @Published var query = ""
    @Published var loading = false
    @Published var status = String(localized: "Apple-Liste noch nicht geladen")
    @Published var active: Firmware?
    @Published var progress: Double?
    @Published var written: Double = 0
    @Published var expected: Double = 0
    @Published var mbits: Double?
    @Published var phase = ""
    @Published var finished: URL?
    @Published var error: String?
    private var download: PackageDownload?
    private var peerRequest: PeerRequest?
    private var sample: (time: TimeInterval, bytes: Int64) = (0, 0)
    private var cancelled = false
    /// Verification state (#3) and interrupted-download resume (#4).
    @Published var verifying: String?
    @Published var verifyResults: [String: VerifyResult] = [:]
    @Published var confirmCleanup = false
    enum Section: Hashable { case device, download, flasher }
    @Published var section: Section = .device

    var visible: [Firmware] { query.isEmpty ? items : items.filter { $0.matches(query: query) } }
    var downloading: Bool { active != nil && finished == nil }
    func resumeFile(_ item: Firmware) -> URL { folder.appendingPathComponent(item.fileName + ".resume") }
    func canResume(_ item: Firmware) -> Bool { existing(item) == nil && FileManager.default.fileExists(atPath: resumeFile(item).path) }

    /// Checks a finished IPSW against Apple's published SHA-1 (the mobile list carries no size) (#3).
    func verify(_ item: Firmware) async {
        guard let file = existing(item), verifying == nil else { return }
        verifying = item.fileName
        defer { verifying = nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
        let sha: String? = item.sha1 == nil ? nil : await Task.detached(priority: .userInitiated) { try? FirmwareCatalog.sha1(of: file) }.value
        let result = FileVerify.result(actualSize: size, expectedSize: nil, actualSHA1: sha, expectedSHA1: item.sha1)
        verifyResults[item.id] = result
        if result == .ok { markConfirmed(file) }
    }

    // MARK: Checksum before flashing

    /// SHA-1 per IPSW file name from Apple's list, including older versions not shown in the list.
    private(set) var checksums: [String: String] = [:]
    func expectedSHA1(for file: URL) -> String? {
        items.first { $0.fileName == file.lastPathComponent }?.sha1 ?? checksums[file.lastPathComponent]
    }
    /// Files already confirmed against Apple's SHA-1, keyed by path, as "size:modification time".
    /// An unchanged file is not hashed again; any change to size or date forces a new check.
    private static let confirmedKey = "confirmedIPSW"
    private static func stamp(_ file: URL) -> String? {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        return "\(size):\(date.timeIntervalSinceReferenceDate)"
    }
    func markConfirmed(_ file: URL) {
        guard let stamp = Self.stamp(file) else { return }
        var saved = UserDefaults.standard.dictionary(forKey: Self.confirmedKey) as? [String: String] ?? [:]
        saved = saved.filter { FileManager.default.fileExists(atPath: $0.key) }
        saved[file.standardizedFileURL.path] = stamp
        UserDefaults.standard.set(saved, forKey: Self.confirmedKey)
    }
    private func isConfirmed(_ file: URL) -> Bool {
        guard let stamp = Self.stamp(file) else { return false }
        return (UserDefaults.standard.dictionary(forKey: Self.confirmedKey) as? [String: String])?[file.standardizedFileURL.path] == stamp
    }

    enum Preflight: Equatable { case confirmed, alreadyConfirmed, noReference, mismatch }
    /// Compares an IPSW with Apple's published SHA-1 right before it is flashed – also files chosen by hand.
    func checkBeforeFlash(_ file: URL, isCancelled: @escaping @Sendable () -> Bool,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> Preflight {
        // A list download already in progress (e.g. the tab just opened) must finish first, or the check would be skipped.
        var waited = 0
        while loading && waited < 900 {               // at most 90 s, like the list's own timeout
            if isCancelled() { throw CancellationError() }
            try? await Task.sleep(nanoseconds: 100_000_000); waited += 1
        }
        if checksums.isEmpty { await load(quiet: true) }
        guard let expected = expectedSHA1(for: file) else { return .noReference }
        if isConfirmed(file) { return .alreadyConfirmed }
        let actual = try await Task.detached(priority: .userInitiated) {
            try FirmwareCatalog.sha1(of: file, isCancelled: isCancelled, progress: progress)
        }.value
        guard actual == expected else { return .mismatch }
        markConfirmed(file)
        return .confirmed
    }

    /// Apple's IPSW size via a HEAD request (the list omits it), for the free-space check (#5).
    private func remoteSize(_ url: URL) async -> Int64? {
        var request = URLRequest(url: url, timeoutInterval: 30); request.httpMethod = "HEAD"
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, http.expectedContentLength > 0 else { return nil }
        return http.expectedContentLength
    }

    /// IPSW files in the folder that Apple no longer lists (superseded or unrelated) (#10).
    func cleanupCandidates() -> [(url: URL, bytes: Int64)] {
        guard !items.isEmpty else { return [] }
        let current = Set(items.map(\.fileName))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "ipsw" && !current.contains($0.lastPathComponent) }
            .map { ($0, Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
            .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }
    func trash(_ urls: [URL]) {
        for url in urls { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    }

    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    /// Save folder for IPSW files: Downloads by default, or the folder the user picked (remembered).
    @Published private(set) var folder: URL = FirmwareStore.savedFolder()
    private static let folderKey = "firmwareFolder"
    private static func savedFolder() -> URL {
        var isDirectory: ObjCBool = false
        if let path = UserDefaults.standard.string(forKey: folderKey),
           FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return downloads
    }
    var usesDownloads: Bool { folder.standardizedFileURL.path == Self.downloads.standardizedFileURL.path }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = String(localized: "Hier speichern")
        panel.message = String(localized: "Ordner für iPhone-, iPad- und iPod-Firmware (IPSW) wählen")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            error = String(localized: "In diesen Ordner kann OS Studio nicht schreiben:\n\(url.path)\nBitte einen anderen Ordner wählen."); return
        }
        folder = url
        UserDefaults.standard.set(url.path, forKey: Self.folderKey)
    }
    func resetFolder() {
        folder = Self.downloads
        UserDefaults.standard.removeObject(forKey: Self.folderKey)
    }
    func existing(_ item: Firmware) -> URL? {
        let url = folder.appendingPathComponent(item.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func load(quiet: Bool = false) async {
        guard !loading else { return }
        loading = true; status = String(localized: "Apple-Liste wird geladen …")
        defer { loading = false }
        do {
            var request = URLRequest(url: FirmwareCatalog.url, timeoutInterval: 60)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw failure(String(localized: "Apple-Liste nicht erreichbar.")) }
            let plain = (try? Gzip.decompress(data)) ?? data
            let (parsed, sums) = await Task.detached(priority: .userInitiated) { (FirmwareCatalog.parse(plain), FirmwareCatalog.checksums(plain)) }.value
            guard !parsed.isEmpty else { throw failure(String(localized: "Apple-Liste enthält keine Firmware.")) }
            items = parsed; checksums = sums
            Task { await loadSigning() }
            status = "\(parsed.count) aktuelle Firmware-Dateien · direkt von Apple (updates.cdn-apple.com)"
        } catch {
            status = String(localized: "Liste konnte nicht geladen werden")
            if !quiet { self.error = error.localizedDescription }
        }
    }

    /// nil = unknown (not checked, offline or not in the list).
    func signed(_ item: Firmware) -> Bool? {
        SigningStatus.status(devices: item.devices, build: item.build, in: signing)
    }

    /// Asks ipsw.me once per iOS version in the list whether Apple still signs it. Only the version number is sent.
    func loadSigning() async {
        guard checkSigning else { return }
        var result: [String: Bool] = [:]
        for version in Set(items.map(\.version)).sorted() {
            guard let url = SigningStatus.url(version: version) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("OS Studio", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            result.merge(SigningStatus.parse(data)) { _, new in new }
        }
        if checkSigning { signing = result }
    }

    func start(_ item: Firmware, studio: StudioModel) async {
        guard !downloading, !studio.busy, !studio.loading else { return }
        if let file = existing(item) {
            error = String(localized: "\(item.fileName) liegt bereits im gewählten Ordner.\n\(file.path)")
            NSWorkspace.shared.activateFileViewerSelecting([file]); return
        }
        studio.busy = true
        defer { studio.busy = false; download = nil; mbits = nil; DockProgress.clear() }
        active = item; finished = nil; progress = 0; written = 0; expected = 0; cancelled = false
        phase = String(localized: "IPSW wird geladen")
        let destination = folder
        guard FileManager.default.isWritableFile(atPath: destination.path) else {
            error = String(localized: "In den gewählten Ordner kann nicht geschrieben werden:\n\(destination.path)\nBitte unter „Speicherort“ einen anderen Ordner wählen.")
            active = nil; progress = nil; return
        }
        phase = String(localized: "Speicherplatz wird geprüft …")
        if let size = await remoteSize(item.url), !Disk.hasSpace(forPath: destination.path, need: size) {
            let free = Disk.freeBytes(forPath: destination.path).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unbekannt"
            error = String(localized: "Nicht genügend Speicherplatz in „\(destination.lastPathComponent)“.\nBenötigt: \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)), frei: \(free).")
            active = nil; progress = nil; phase = ""; return
        }
        let target = destination.appendingPathComponent(item.fileName)
        let partial = destination.appendingPathComponent(item.fileName + ".download")
        let resume = resumeFile(item)
        var resumeData = try? Data(contentsOf: resume)
        var downloader = PackageDownload(); download = downloader
        sample = (ProcessInfo.processInfo.systemUptime, 0)
        phase = resumeData != nil ? String(localized: "Download wird fortgesetzt …") : String(localized: "IPSW wird geladen …")
        // Another Mac in the workshop already has this file: copy it over the network instead of loading it from Apple.
        // Only with Apple's checksum, so a copy from another Mac is never used unverified.
        var verified = false
        var source = ""
        if let sha1 = item.sha1, resumeData == nil, FirmwareShare.shared.enabled {
            await FirmwareShare.shared.refreshLists()
            if let peer = FirmwareShare.shared.peer(having: item.fileName), !cancelled {
                phase = String(localized: "Wird von „\(peer.name)“ im Netzwerk geladen …")
                try? FileManager.default.removeItem(at: partial)
                let request = PeerRequest(endpoint: peer.endpoint); peerRequest = request
                do {
                    _ = try await request.run(path: FirmwareShareProtocol.path(for: item.fileName), to: partial) { [weak self] written, expected in
                        Task { @MainActor in self?.report(written: written, expected: expected) }
                    }
                    peerRequest = nil; mbits = nil
                    phase = String(localized: "Prüfsumme wird geprüft …"); progress = nil
                    let actual = try await Task.detached(priority: .userInitiated) { try FirmwareCatalog.sha1(of: partial) }.value
                    if actual == sha1 { verified = true; source = peer.name }
                } catch { peerRequest = nil }
                if cancelled {
                    try? FileManager.default.removeItem(at: partial)
                    active = nil; progress = nil; phase = ""; return
                }
                if !verified {
                    try? FileManager.default.removeItem(at: partial)
                    phase = String(localized: "Netzwerk-Kopie nicht verwendbar – lade von Apple …")
                    progress = 0; written = 0; expected = 0
                    sample = (ProcessInfo.processInfo.systemUptime, 0)
                }
            }
        }
        do {
            var retry = 0
            while !verified {
                do {
                    _ = try await downloader.run(item.url, to: partial, resumeFrom: resumeData) { [weak self] written, expected in
                        Task { @MainActor in self?.report(written: written, expected: expected) }
                    }
                    break
                } catch {
                    // Short network drop: wait and continue where it stopped, without the user having to press anything.
                    guard !cancelled, retry < DownloadRetry.delays.count, DownloadRetry.isTransient(error),
                          let data = downloader.resumeData else { throw error }
                    try? data.write(to: resume, options: .atomic)
                    resumeData = data; mbits = nil
                    let delay = DownloadRetry.delays[retry]; retry += 1
                    for left in stride(from: delay, to: 0, by: -1) {
                        phase = String(localized: "Verbindung unterbrochen – weiter in \(left) s (Versuch \(retry) von \(DownloadRetry.delays.count)) …")
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if cancelled { throw URLError(.cancelled) }
                    }
                    phase = String(localized: "Download wird fortgesetzt …")
                    downloader = PackageDownload(); download = downloader
                    sample = (ProcessInfo.processInfo.systemUptime, Int64(written))
                }
            }
            try? FileManager.default.removeItem(at: resume)
            mbits = nil
            if let sha1 = item.sha1, !verified {
                phase = String(localized: "Prüfsumme wird geprüft …"); progress = nil
                let actual = try await Task.detached(priority: .userInitiated) { try FirmwareCatalog.sha1(of: partial) }.value
                guard actual == sha1 else {
                    try? FileManager.default.removeItem(at: partial)
                    throw failure(String(localized: "Die Prüfsumme stimmt nicht mit Apples Angabe überein. Die Datei wurde gelöscht; bitte erneut laden."))
                }
            }
            try FileManager.default.moveItem(at: partial, to: target)
            finished = target; progress = 100; verifyResults[item.id] = nil
            if item.sha1 != nil { markConfirmed(target) }
            let place = destination.lastPathComponent
            phase = item.sha1 == nil ? String(localized: "Fertig · gespeichert in „\(place)“") : String(localized: "Fertig · Prüfsumme bestätigt · gespeichert in „\(place)“")
            if !source.isEmpty { phase += " · " + String(localized: "aus dem Netzwerk von „\(source)“") }
            ActivityLog.shared.record(.firmware, Self.historyTitle(item), detail: phase, success: true)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            // Keep resume data so the user can continue instead of restarting the multi-GB download (#4).
            if let data = downloader.resumeData { try? data.write(to: resume, options: .atomic) }
            else if !cancelled && (error as? URLError)?.code != .cancelled {
                // Stale or rejected resume data would make every "Fortsetzen" fail again; start fresh next time.
                try? FileManager.default.removeItem(at: resume)
            }
            active = nil; progress = nil
            if cancelled || (error as? URLError)?.code == .cancelled {
                phase = downloader.resumeData != nil ? String(localized: "Abgebrochen · kann fortgesetzt werden") : ""
                return
            }
            ActivityLog.shared.record(.firmware, Self.historyTitle(item), detail: ActivityLog.firstLine(error.localizedDescription), success: false)
            self.error = String(localized: "Download fehlgeschlagen.\n\(error.localizedDescription)") + (downloader.resumeData != nil ? String(localized: "\n\nDer Download kann fortgesetzt werden.") : "")
        }
    }
    func cancel() { cancelled = true; download?.cancel(); peerRequest?.cancel() }
    /// "iOS 27.2.1 (24C…) · iPhone 16, iPhone 16 Plus …"
    static func historyTitle(_ item: Firmware) -> String {
        let names = item.deviceNames
        return "\(item.platform) \(item.version) (\(item.build)) · " + names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " …" : "")
    }
    func dismiss() { active = nil; finished = nil; progress = nil; phase = "" }

    private func report(written: Int64, expected: Int64) {
        guard downloading else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - sample.time >= 1 else { return }
        mbits = Double(written - sample.bytes) * 8 / (now - sample.time) / 1_000_000
        sample = (now, written)
        self.written = Double(written); self.expected = Double(max(expected, 0))
        progress = expected > 0 ? Double(written) / Double(expected) * 100 : nil
        DockProgress.show(expected > 0 ? Double(written) / Double(expected) : nil,
                          title: String(localized: "IPSW laden"), detail: active?.fileName ?? "")
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "OSStudio", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

struct FirmwareView: View {
    @ObservedObject var store: FirmwareStore
    @ObservedObject var flasher: FlasherStore
    @ObservedObject var studio: StudioModel
    @ObservedObject var photos: DevicePhotoStore
    @ObservedObject private var share = FirmwareShare.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                PageHeader(title: title, subtitle: subtitle)
                Spacer(minLength: 12)
                if store.section == .device { DeviceHeaderButtons(store: flasher) }
            }
            switch store.section {
            case .download: downloadList
            case .device: DeviceView(store: flasher, firmware: store, studio: studio, photos: photos)
            case .flasher: FlasherView(store: flasher, firmware: store, studio: studio)
            }
        }
        .task { if store.items.isEmpty { await store.load() } }
        .alert("Hinweis", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var title: String {
        switch store.section {
        case .download: String(localized: "Firmware laden")
        case .device: String(localized: "Gerät")
        case .flasher: String(localized: "Flasher (IPSW)")
        }
    }

    private var subtitle: String {
        switch store.section {
        case .download: String(localized: "Aktuelle Firmware (IPSW) direkt von Apple laden. Es wird nur heruntergeladen – kein Gerät wird verändert.")
        case .device: String(localized: "Angeschlossenes iPhone, iPad oder Mac (Apple Silicon) – reparieren (Daten bleiben) oder neu flashen.")
        case .flasher: String(localized: "Eine eigene IPSW-Datei auf ein angeschlossenes iPhone oder iPad bringen.")
        }
    }

    /// 0 Alle, 1 iPhone, 2 iPad, 3 Nur geladene
    @State private var filter = 0
    private var shown: [Firmware] {
        store.visible.filter {
            switch filter {
            case 1: $0.family == .iPhone
            case 2: $0.family == .iPad
            case 3: store.existing($0) != nil
            default: true
            }
        }
    }
    private var downloaded: [Firmware] { store.items.filter { store.existing($0) != nil } }

    @ViewBuilder private var downloadList: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 0, height: 0).task { await share.refreshLists() }   // which IPSW files the other Macs have right now
            SearchField(prompt: String(localized: "Gerät, Modell oder Version …"), text: $store.query)
            FilterChips(options: [String(localized: "Alle"), "iPhone", "iPad", String(localized: "Nur geladene")], selection: $filter)
            Button { Task { await store.load() } } label: { Image(systemName: "arrow.clockwise") }
                .help("Apple-Liste neu laden").disabled(store.loading || store.downloading)
        }
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                if store.loading { ProgressView(store.status).padding() }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                    ForEach(shown) { item in tile(item) }
                }
                if !store.loading && shown.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.largeTitle)
                        Text("Keine passende Firmware").font(.headline)
                        Text("Apple listet pro Gerät nur die aktuelle Version.").foregroundStyle(.secondary)
                    }.padding(32).frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            downloadsPanel.frame(width: 270)
        }
        Text(store.status + String(localized: " · Ältere Versionen führt Apple nicht mehr auf und signiert sie meist nicht mehr."))
            .font(.caption).foregroundStyle(.secondary)
    }

    /// One device family entry: Apple photo, name, version and the one action that fits (Laden / Fortsetzen / Prüfen).
    private func tile(_ item: Firmware) -> some View {
        let file = store.existing(item)
        let isActive = store.active?.id == item.id && store.finished == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                FirmwareArtwork(item: item, photo: photos.image(for: item.devices.last ?? ""))
                    .frame(width: 84, height: 58).id(photos.revision)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    if file != nil { StatusBadge(text: String(localized: "Geladen"), color: .green) }
                    else if !isActive, let peer = share.peer(having: item.fileName) {
                        StatusBadge(text: String(localized: "Im Netzwerk"), color: .teal)
                            .help(String(localized: "Liegt schon auf „\(peer.name)“ – „Laden“ holt die Datei über das lokale Netzwerk statt von Apple."))
                    }
                    else if isActive, let value = store.progress { StatusBadge(text: "\(Int(value)) %", color: .blue) }
                    SigningBadge(signed: store.signed(item))
                }
            }
            Text(item.deviceNames.first ?? item.fileName).font(.headline).lineLimit(1)
                .help(item.deviceNames.joined(separator: "\n"))
            Text(item.deviceNames.count > 1 ? "\(item.platform) \(item.version) · +\(item.deviceNames.count - 1) " + String(localized: "weitere") : "\(item.platform) \(item.version) · \(item.build)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if isActive {
                StudioBar(value: store.progress.map { $0 / 100 })
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let file {
                    verifyBadge(item)
                    Spacer(minLength: 0)
                    if store.verifying == item.fileName { ProgressView().controlSize(.small) }
                    else {
                        Button { Task { await store.verify(item) } } label: { Image(systemName: "checkmark.seal") }
                            .disabled(store.verifying != nil)
                            .help(item.sha1 == nil ? String(localized: "Für dieses Gerät veröffentlicht Apple keine Prüfsumme.") : String(localized: "Vergleicht die Datei mit Apples SHA-1-Prüfsumme."))
                    }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Image(systemName: "folder") }.help("Im Finder zeigen")
                } else if store.canResume(item) {
                    Spacer(minLength: 0)
                    Button("Fortsetzen", systemImage: "play.fill") { Task { await store.start(item, studio: studio) } }
                        .buttonStyle(.borderedProminent).disabled(store.downloading || studio.busy || studio.loading)
                        .help("Setzt den abgebrochenen Download fort.")
                } else if !isActive {
                    Spacer(minLength: 0)
                    Button("Laden", systemImage: "arrow.down") { Task { await store.start(item, studio: studio) } }
                        .buttonStyle(.borderedProminent).disabled(store.downloading || studio.busy || studio.loading)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .card()
    }

    /// Right column: running download, finished files, folder and cleanup.
    private var downloadsPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Downloads").font(.caption.weight(.bold)).foregroundStyle(.secondary).textCase(.uppercase)
            if let item = store.active {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.deviceNames.first ?? item.fileName).font(.callout.weight(.semibold)).lineLimit(1)
                        Spacer()
                        if let value = store.progress { Text("\(Int(value)) %").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    StudioBar(value: store.progress.map { $0 / 100 })
                    Text(store.expected > 0 ? String(format: "%.2f von %.2f GB", store.written / 1e9, store.expected / 1e9) + (store.mbits.map { String(format: " · %.0f Mbit/s", $0) } ?? "") : store.phase)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        if store.finished != nil {
                            Button("Im Finder") { if let file = store.finished { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                            Button("Schließen") { store.dismiss() }
                        } else {
                            Button("Abbrechen", role: .cancel) { store.cancel() }
                        }
                    }.controlSize(.small)
                }
            }
            if downloaded.isEmpty && store.active == nil {
                Text("Noch nichts geladen. Laden startet nur den Download – am Gerät ändert sich nichts.").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(downloaded) { item in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.deviceNames.first ?? item.fileName).font(.callout.weight(.semibold)).lineLimit(1)
                                Text("\(item.platform) \(item.version)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            verifyBadge(item).labelStyle(.iconOnly)
                            if let file = store.existing(item) {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Image(systemName: "folder") }
                                    .buttonStyle(.borderless).help("Im Finder zeigen")
                            }
                        }
                    }
                }
            }
            if photos.loading && photos.total > 0 {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Gerätefotos \(photos.loaded)/\(photos.total)") }
                    .font(.caption).foregroundStyle(.secondary)
            }
            cleanupBar
            if share.enabled && !share.peers.isEmpty {
                Label(share.peers.count == 1 ? String(localized: "Im Netzwerk: \(share.peers[0].name)") : String(localized: "Im Netzwerk: \(share.peers.count) Macs mit OS Studio"),
                      systemImage: "network")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(share.peers.map(\.name).joined(separator: "\n"))
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("Speicherort: ").foregroundColor(.secondary) + Text(store.usesDownloads ? "Downloads" : store.folder.path)
                } icon: { Image(systemName: "folder") }
                .font(.caption).lineLimit(1).truncationMode(.middle).help(store.folder.path)
                HStack {
                    Button("Ändern …") { store.chooseFolder() }.disabled(store.downloading)
                    if !store.usesDownloads { Button("Downloads verwenden") { store.resetFolder() }.disabled(store.downloading) }
                }.controlSize(.small)
            }
        }
        .padding(16).frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    @ViewBuilder private var cleanupBar: some View {
        let candidates = store.cleanupCandidates()
        if !candidates.isEmpty {
            let total = candidates.reduce(Int64(0)) { $0 + $1.bytes }
            VStack(alignment: .leading, spacing: 6) {
                Label("\(candidates.count) ältere IPSW-Datei(en) im Ordner · \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", systemImage: "trash")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Aufräumen …") { store.confirmCleanup = true }.controlSize(.small)
            }
            .confirmationDialog("Ältere Firmware-Dateien in den Papierkorb legen?", isPresented: $store.confirmCleanup, titleVisibility: .visible) {
                Button("\(candidates.count) Datei(en) in den Papierkorb", role: .destructive) { store.trash(candidates.map(\.url)) }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text(String(localized: "Diese IPSW-Dateien stehen nicht mehr in Apples aktueller Liste:\n") + candidates.map { $0.url.lastPathComponent }.joined(separator: "\n") + String(localized: "\n\nSie werden in den Papierkorb verschoben und sind wiederherstellbar."))
            }
        }
    }

    @ViewBuilder private func verifyBadge(_ item: Firmware) -> some View {
        switch store.verifyResults[item.id] {
        case .ok: Label("Geprüft", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
        case .wrongChecksum: Label("Prüfsumme falsch", systemImage: "xmark.seal.fill").font(.caption).foregroundStyle(.red)
        case .wrongSize: Label("Unvollständig", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .noReference: Label("Keine Prüfsumme", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
        case .missing, .none: EmptyView()
        }
    }
}

/// Tile like the macOS installer artwork: device outline matching the model's design plus the OS version.
struct FirmwareArtwork: View {
    let item: Firmware
    var photo: NSImage? = nil
    private var symbol: String {
        let candidates: [String]
        switch item.design {
        case .homeButton: candidates = ["iphone.gen1", "iphone.homebutton", "iphone"]
        case .notch: candidates = ["iphone.gen2", "iphone"]
        case .dynamicIsland: candidates = ["iphone.gen3", "iphone"]
        case .padHomeButton: candidates = ["ipad.gen1", "ipad.homebutton", "ipad"]
        case .padFullScreen: candidates = ["ipad.gen2", "ipad"]
        case .pod: candidates = ["ipodtouch", "iphone.homebutton", "iphone"]
        }
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "iphone"
    }
    private var colors: [Color] {
        switch item.family {
        case .iPhone: [Color(red: 0.18, green: 0.48, blue: 0.98), Color(red: 0.45, green: 0.28, blue: 0.95)]
        case .iPad: [Color(red: 0.98, green: 0.55, blue: 0.20), Color(red: 0.93, green: 0.27, blue: 0.45)]
        case .iPod: [Color(red: 0.20, green: 0.75, blue: 0.55), Color(red: 0.10, green: 0.55, blue: 0.75)]
        }
    }
    var body: some View {
        if let photo {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                Image(nsImage: photo).resizable().interpolation(.high).antialiased(true).scaledToFit().padding(5)
                Text("\(item.platform) \(item.version.split(separator: ".").first ?? "")")
                    .font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Color.black.opacity(0.65), in: Capsule()).padding(4)
            }
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
            .accessibilityLabel("\(item.deviceNames.first ?? "Gerät"), Foto von Apple")
        } else {
            symbolTile.frame(width: 58, height: 58).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var symbolTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 24, weight: .regular)).foregroundStyle(.white)
                Text("\(item.platform) \(item.version.split(separator: ".").first ?? "")")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }.padding(4)
        }
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
        .accessibilityLabel("\(item.deviceNames.first ?? "Gerät") Firmware-Symbol")
    }
}

/// "Signiert" (green) or "Nicht signiert" (red): whether Apple still lets devices install this firmware.
struct SigningBadge: View {
    let signed: Bool?
    var body: some View {
        if let signed {
            StatusBadge(text: signed ? String(localized: "Signiert") : String(localized: "Nicht signiert"), color: signed ? .green : .red)
                .help(signed ? String(localized: "Apple signiert diese Version noch – sie lässt sich installieren.")
                             : String(localized: "Apple signiert diese Version nicht mehr – das Gerät würde sie ablehnen."))
        }
    }
}
