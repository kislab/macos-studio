import Foundation
import Network
import StudioCore

/// Shares downloaded IPSW files with OS Studio on other Macs in the same network (Bonjour) and fetches
/// them from there instead of downloading the same 8 GB from Apple again. Read-only, IPSW files only,
/// and a copy from another Mac is only kept when it matches Apple's SHA-1.
@MainActor final class FirmwareShare: ObservableObject {
    static let shared = FirmwareShare()

    struct Peer: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
        var files: [String: Int64] = [:]
        var installers: [FirmwareShareProtocol.InstallerEntry] = []
        /// nil until asked; false when the last request did not get through (firewall, old version gone, …).
        var reachable: Bool?
    }

    /// macOS installer apps this Mac offers (name → path and size); read by the server off the main actor.
    final class Offers: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: (path: String, size: Int64)] = [:]
        func set(_ new: [String: (path: String, size: Int64)]) { lock.lock(); items = new; lock.unlock() }
        func get() -> [String: (path: String, size: Int64)] { lock.lock(); defer { lock.unlock() }; return items }
    }
    nonisolated static let offers = Offers()

    /// Running transfer of an installer app from another Mac (shown on "Installer lokal").
    struct InstallerTransfer: Equatable {
        let name: String
        let peer: String
        var received: Int64 = 0
        var total: Int64
        var phase: String
    }
    @Published var installerTransfer: InstallerTransfer?

    /// A file or installer another Mac is fetching from this Mac right now.
    struct Upload: Identifiable, Equatable {
        let id: UUID
        let name: String
        let client: String
        let installer: Bool
        var sent: Int64
        let total: Int64
        /// 0–100, capped (a tar stream is a little larger than the files in it).
        var percent: Double { total > 0 ? min(100, Double(sent) / Double(total) * 100) : 0 }
    }
    @Published private(set) var uploads: [Upload] = []

    fileprivate func report(_ upload: Upload, done: Bool) {
        if done { uploads.removeAll { $0.id == upload.id; }; return }
        if let index = uploads.firstIndex(where: { $0.id == upload.id }) { uploads[index] = upload } else { uploads.append(upload) }
    }

    /// The upload of one installer app to another Mac, if one is running.
    func upload(ofInstaller name: String) -> Upload? { uploads.first { $0.installer && $0.name == name } }
    /// macOS refused this Mac's connections into the local network (Privacy › Local Network is off for OS Studio).
    @Published private(set) var localNetworkDenied = false
    /// The firewall of this Mac blocks incoming connections for OS Studio: other Macs cannot fetch anything from here.
    @Published private(set) var firewallBlocks = false

    /// Reads this Mac's firewall settings (no administrator rights needed).
    func checkFirewall() async {
        let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        guard FileManager.default.isExecutableFile(atPath: tool),
              let state = try? await Command().run(tool, ["--getglobalstate"], timeout: 10),
              state.output.contains("State = 1") || state.output.contains("State = 2") else { firewallBlocks = false; return }
        let all = try? await Command().run(tool, ["--getblockall"], timeout: 10)
        let app = try? await Command().run(tool, ["--getappblocked", Bundle.main.bundlePath], timeout: 10)
        firewallBlocks = (all?.output.contains("enabled") ?? false) || (app?.output.contains("is blocked") ?? false)
    }

    /// Paths of the local installers that are really offered (complete and with a readable size).
    @Published private(set) var offered: Set<String> = []
    var installerRequest: PeerRequest?

    @Published private(set) var peers: [Peer] = []
    @Published var enabled = UserDefaults.standard.object(forKey: AppSettings.shareFirmwareKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: AppSettings.shareFirmwareKey)
            if enabled { start() } else { stop() }
        }
    }

    private let instance = UUID().uuidString
    private var listener: NWListener?
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "OSStudio.FirmwareShare")

    func start() {
        guard enabled else { return }
        if listener == nil { startListener() }
        if browser == nil { startBrowser() }
    }

    func stop() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        peers = []
    }

    /// Another Mac that has this file, preferring one that has finished listing.
    func peer(having name: String) -> Peer? { peers.first { $0.files[name] != nil } }

    /// Offers the complete local installers to other Macs (only the ones ready for USB).
    func offer(_ items: [LocalInstaller]) {
        var offered: [String: (path: String, size: Int64)] = [:]
        for item in items where item.preparationIssue == nil {
            let name = URL(fileURLWithPath: item.path).lastPathComponent
            guard let size = item.bytes, FirmwareShareProtocol.isInstallerName(name), offered[name] == nil else { continue }
            offered[name] = (item.path, size)
        }
        Self.offers.set(offered)
        let paths = Set(offered.values.map(\.path))
        if paths != self.offered { self.offered = paths }
    }

    /// Installers on other Macs that this Mac does not have yet (one entry per name).
    func networkInstallers(excluding local: Set<String>) -> [(peer: Peer, entry: FirmwareShareProtocol.InstallerEntry)] {
        var seen = local
        var found: [(peer: Peer, entry: FirmwareShareProtocol.InstallerEntry)] = []
        for peer in peers {
            for entry in peer.installers where !seen.contains(entry.name) {
                seen.insert(entry.name)
                found.append((peer, entry))
            }
        }
        return found.sorted { $0.entry.name.localizedStandardCompare($1.entry.name) == .orderedAscending }
    }

    /// Asks every Mac in the network which IPSW files and macOS installers it has.
    func refreshLists() async {
        guard enabled else { return }
        typealias Lists = (id: String, files: [String: Int64], installers: [FirmwareShareProtocol.InstallerEntry], reachable: Bool, denied: Bool)
        await withTaskGroup(of: Lists.self) { group in
            for peer in peers {
                group.addTask {
                    var files: [String: Int64] = [:]
                    var reachable = false
                    do {
                        let data = try await PeerRequest(endpoint: peer.endpoint).run(path: "/list", maxBody: 1 << 20)
                        reachable = true
                        if let entries = try? JSONDecoder().decode([FirmwareShareProtocol.Entry].self, from: data) {
                            files = Dictionary(entries.map { ($0.name, $0.size) }, uniquingKeysWith: { first, _ in first })
                        }
                    } catch PeerRequest.Failure.denied {
                        return (peer.id, [:], [], false, true)
                    } catch {}
                    guard reachable else { return (peer.id, [:], [], false, false) }
                    // OS Studio before 1.19 answers 404 here: no installers.
                    var installers: [FirmwareShareProtocol.InstallerEntry] = []
                    if let data = try? await PeerRequest(endpoint: peer.endpoint).run(path: "/installers", maxBody: 1 << 20),
                       let entries = try? JSONDecoder().decode([FirmwareShareProtocol.InstallerEntry].self, from: data) {
                        installers = entries.filter { FirmwareShareProtocol.isInstallerName($0.name) && $0.size > 0 }
                    }
                    return (peer.id, files, installers, true, false)
                }
            }
            var denied = false, reached = false
            defer { if denied && !reached { localNetworkDenied = true } else if reached || peers.isEmpty { localNetworkDenied = false } }
            for await lists in group {
                denied = denied || lists.denied
                reached = reached || lists.reachable
                if let index = peers.firstIndex(where: { $0.id == lists.id }) {
                    peers[index].files = lists.files
                    peers[index].installers = lists.installers
                    peers[index].reachable = lists.reachable
                }
            }
        }
    }

    // MARK: Server

    private func startListener() {
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let listener = try NWListener(using: parameters)
            var txt = NWTXTRecord()
            txt["id"] = instance
            listener.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: FirmwareShareProtocol.serviceType, domain: nil, txtRecord: txt)
            let queue = queue
            listener.newConnectionHandler = { connection in FirmwareShare.serve(connection, on: queue) }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed = state { Task { @MainActor in self?.listener?.cancel(); self?.listener = nil } }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("Firmware-Freigabe konnte nicht starten: %@", error.localizedDescription)
        }
    }

    /// The firmware folder as chosen in OS Studio (same rule as FirmwareStore).
    nonisolated static func sharedFolder() -> URL {
        var isDirectory: ObjCBool = false
        if let path = UserDefaults.standard.string(forKey: "firmwareFolder"),
           FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    nonisolated private static func serve(_ connection: NWConnection, on queue: DispatchQueue) {
        connection.start(queue: queue)
        readHead(connection, buffer: Data()) { head in
            guard let head, let (method, request) = FirmwareShareProtocol.parseRequest(head) else {
                return finish(connection, FirmwareShareProtocol.responseHead(status: 400, length: 0))
            }
            let folder = sharedFolder()
            let client = FirmwareShareProtocol.clientName(in: head) ?? String(localized: "einen anderen Mac")
            switch request {
            case .notFound:
                finish(connection, FirmwareShareProtocol.responseHead(status: method == "GET" || method == "HEAD" ? 404 : 405, length: 0))
            case .list:
                let body = (try? JSONEncoder().encode(FirmwareShareProtocol.entries(in: folder))) ?? Data("[]".utf8)
                var data = FirmwareShareProtocol.responseHead(status: 200, length: Int64(body.count), type: "application/json")
                if method == "GET" { data.append(body) }
                finish(connection, data)
            case .file(let name):
                guard let file = FirmwareShareProtocol.file(named: name, in: folder),
                      let handle = try? FileHandle(forReadingFrom: file.url) else {
                    return finish(connection, FirmwareShareProtocol.responseHead(status: 404, length: 0))
                }
                connection.send(content: FirmwareShareProtocol.responseHead(status: 200, length: file.size), completion: .contentProcessed { error in
                    guard error == nil, method == "GET" else { try? handle.close(); return connection.cancel() }
                    sendChunks(connection, handle, UploadTracker(name: name, client: client, installer: false, total: file.size))
                })
            case .installers:
                let list = offers.get().map { FirmwareShareProtocol.InstallerEntry(name: $0.key, size: $0.value.size) }.sorted { $0.name < $1.name }
                let body = (try? JSONEncoder().encode(list)) ?? Data("[]".utf8)
                var data = FirmwareShareProtocol.responseHead(status: 200, length: Int64(body.count), type: "application/json")
                if method == "GET" { data.append(body) }
                finish(connection, data)
            case .installer(let name):
                // Only an offered installer that is still complete and still the same real folder.
                guard let offered = offers.get()[name], let current = LocalInstaller.inspect(offered.path),
                      current.preparationIssue == nil, let size = current.bytes else {
                    return finish(connection, FirmwareShareProtocol.responseHead(status: 404, length: 0))
                }
                guard method == "GET" else { return finish(connection, FirmwareShareProtocol.streamHead(contentSize: size)) }
                streamTar(connection, app: URL(fileURLWithPath: current.path), size: size,
                          tracker: UploadTracker(name: name, client: client, installer: true, total: size))
            }
        }
    }

    nonisolated private static func readHead(_ connection: NWConnection, buffer: Data, done: @escaping (String?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                return done(String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            }
            if complete || error != nil || buffer.count > 16_384 { return done(nil) }
            readHead(connection, buffer: buffer, done: done)
        }
    }

    nonisolated private static func sendChunks(_ connection: NWConnection, _ handle: FileHandle, _ tracker: UploadTracker) {
        guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else {
            try? handle.close()
            tracker.end()
            return connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
        connection.send(content: chunk, completion: .contentProcessed { error in
            if error != nil { try? handle.close(); tracker.end(); connection.cancel() } else { tracker.add(chunk.count); sendChunks(connection, handle, tracker) }
        })
    }

    /// Sends the installer app as an uncompressed tar stream (symlinks, permissions and extended attributes
    /// kept); the stream ends with the connection. On any problem the connection is reset, never closed cleanly.
    nonisolated private static func streamTar(_ connection: NWConnection, app: URL, size: Int64, tracker: UploadTracker) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-c", "-f", "-", "-C", app.deletingLastPathComponent().path, app.lastPathComponent]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            return finish(connection, FirmwareShareProtocol.responseHead(status: 404, length: 0))
        }
        try? pipe.fileHandleForWriting.close()
        tracker.add(0)
        connection.send(content: FirmwareShareProtocol.streamHead(contentSize: size), completion: .contentProcessed { error in
            guard error == nil else { process.terminate(); tracker.end(); return connection.forceCancel() }
            pumpTar(connection, pipe.fileHandleForReading, process, tracker)
        })
    }

    nonisolated private static func pumpTar(_ connection: NWConnection, _ handle: FileHandle, _ process: Process, _ tracker: UploadTracker) {
        DispatchQueue.global(qos: .utility).async {
            let chunk = (try? handle.read(upToCount: 1 << 20)) ?? nil
            guard let chunk, !chunk.isEmpty else {
                process.waitUntilExit()
                try? handle.close()
                tracker.end()
                guard process.terminationStatus == 0 else { return connection.forceCancel() }
                return connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
            connection.send(content: chunk, completion: .contentProcessed { error in
                if error != nil { process.terminate(); try? handle.close(); tracker.end(); connection.forceCancel() }
                else { tracker.add(chunk.count); pumpTar(connection, handle, process, tracker) }
            })
        }
    }

    nonisolated private static func finish(_ connection: NWConnection, _ data: Data) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Discovery

    private func startBrowser() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: FirmwareShareProtocol.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.browser?.cancel(); self?.browser = nil } }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [Peer] = []
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            var id = name
            if case let .bonjour(txt) = result.metadata, let value = txt["id"] { id = value }
            guard id != instance else { continue }        // this Mac's own OS Studio
            var peer = Peer(id: id, name: name, endpoint: result.endpoint)
            if let known = peers.first(where: { $0.id == id }) {
                peer.files = known.files; peer.installers = known.installers; peer.reachable = known.reachable
            }
            found.append(peer)
        }
        let new = found.contains { peer in !peers.contains { $0.id == peer.id } }
        peers = found.sorted { $0.name < $1.name }
        if new { Task { await refreshLists() } }
    }
}

/// Counts what one upload has sent and tells the main actor every 32 MB (in order, via the main queue).
final class UploadTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var upload: FirmwareShare.Upload
    private var reported: Int64 = -1
    private var ended = false

    init(name: String, client: String, installer: Bool, total: Int64) {
        upload = FirmwareShare.Upload(id: UUID(), name: name, client: client, installer: installer, sent: 0, total: total)
    }

    func add(_ bytes: Int) {
        lock.lock()
        upload.sent += Int64(bytes)
        let due = !ended && (reported < 0 || upload.sent - reported >= 32 << 20)
        if due { reported = upload.sent }
        let snapshot = upload
        lock.unlock()
        if due { DispatchQueue.main.async { MainActor.assumeIsolated { FirmwareShare.shared.report(snapshot, done: false) } } }
    }

    func end() {
        lock.lock()
        let first = !ended
        ended = true
        let snapshot = upload
        lock.unlock()
        if first { DispatchQueue.main.async { MainActor.assumeIsolated { FirmwareShare.shared.report(snapshot, done: true) } } }
    }
}

/// One HTTP request to another Mac over a Bonjour endpoint; the body goes into memory or straight into a file.
final class PeerRequest: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unreachable, notFound, broken, denied
        var errorDescription: String? {
            switch self {
            case .unreachable: String(localized: "Der andere Mac ist nicht erreichbar.")
            case .notFound: String(localized: "Der andere Mac hat die Datei nicht mehr.")
            case .broken: String(localized: "Die Übertragung vom anderen Mac wurde unterbrochen.")
            case .denied: String(localized: "macOS erlaubt OS Studio keinen Zugriff auf das lokale Netzwerk.")
            }
        }
    }

    /// This Mac's name, sent along so the other Mac can show who is fetching.
    static let localName = Host.current().localizedName ?? "Mac"

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "OSStudio.PeerRequest")
    private var continuation: CheckedContinuation<Data, Error>?
    private var head = Data()
    private var body = Data()
    private var expected: Int64?
    private var received: Int64 = 0
    private var output: FileHandle?
    private var maxBody = 0
    private var stream = false
    private var headDone = false
    private var announced: Int64 = 0
    private var progress: ((Int64, Int64) -> Void)?
    private var lastActivity = Date()

    init(endpoint: NWEndpoint) {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        connection = NWConnection(to: endpoint, using: parameters)
    }

    func cancel() { queue.async { self.complete(.failure(CancellationError())) } }

    /// Runs `GET path`. With `file` (or `handle`, which is closed at the end), the body is written there and an
    /// empty Data returned. `stream` accepts a body without Content-Length that ends when the connection closes.
    func run(path: String, to file: URL? = nil, handle: FileHandle? = nil, stream: Bool = false, maxBody: Int = 0,
             progress: ((Int64, Int64) -> Void)? = nil) async throws -> Data {
        if let file {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            output = try FileHandle(forWritingTo: file)
        } else if let handle { output = handle }
        self.stream = stream
        self.maxBody = maxBody
        self.progress = progress
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.continuation = continuation
                    self.connection.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            self.connection.send(content: FirmwareShareProtocol.request(path: path, from: Self.localName), completion: .contentProcessed { _ in })
                            self.receive()
                        case .failed, .cancelled: self.complete(.failure(Failure.unreachable))
                        case .waiting(let error):
                            // -65570 = kDNSServiceErr_PolicyDenied: Privacy › Local Network is off for this app.
                            if case .dns(let code) = error, code == -65570 { self.complete(.failure(Failure.denied)) }
                        default: break
                        }
                    }
                    self.connection.start(queue: self.queue)
                    self.watchdog(connectBy: Date().addingTimeInterval(5))
                }
            }
        } onCancel: { self.cancel() }
    }

    private func watchdog(connectBy deadline: Date) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.continuation != nil else { return }
            if self.connection.state != .ready && Date() > deadline { return self.complete(.failure(Failure.unreachable)) }
            if Date().timeIntervalSince(self.lastActivity) > 30 { return self.complete(.failure(Failure.broken)) }
            self.watchdog(connectBy: deadline)
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, self.continuation != nil else { return }
            self.lastActivity = Date()
            if let data, !data.isEmpty {
                do { try self.consume(data) } catch { return self.complete(.failure(error)) }
                self.lastActivity = Date()              // writing may have waited for the disk
            }
            if let expected = self.expected, self.received >= expected { return self.complete(.success(self.body)) }
            if isComplete, error == nil, self.stream, self.headDone, self.expected == nil { return self.complete(.success(self.body)) }
            if isComplete || error != nil { return self.complete(.failure(Failure.broken)) }
            self.receive()
        }
    }

    private func consume(_ data: Data) throws {
        var data = data
        if !headDone {
            head.append(data)
            guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
                if head.count > 16_384 { throw Failure.broken }
                return
            }
            guard let parsed = FirmwareShareProtocol.parseResponseHead(String(decoding: head[..<end.lowerBound], as: UTF8.self)) else { throw Failure.broken }
            guard parsed.status == 200 else { throw parsed.status == 404 ? Failure.notFound : Failure.broken }
            let headText = String(decoding: head[..<end.lowerBound], as: UTF8.self)
            if let length = parsed.length {
                guard output != nil || length <= maxBody else { throw Failure.broken }
                expected = length
            } else {
                guard stream, output != nil else { throw Failure.broken }
                announced = FirmwareShareProtocol.header("X-Content-Size", in: headText).flatMap { Int64($0) } ?? 0
            }
            headDone = true
            data = Data(head[end.upperBound...])
            head = Data()
        }
        guard !data.isEmpty else { return }
        if let output { try output.write(contentsOf: data) } else { body.append(data) }
        received += Int64(data.count)
        progress?(received, expected ?? announced)
    }

    private func complete(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        try? output?.close(); output = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}
