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
    }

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

    /// Asks every Mac in the network which IPSW files it has.
    func refreshLists() async {
        guard enabled else { return }
        await withTaskGroup(of: (String, [String: Int64]?).self) { group in
            for peer in peers {
                group.addTask {
                    let request = PeerRequest(endpoint: peer.endpoint)
                    guard let data = try? await request.run(path: "/list", maxBody: 1 << 20),
                          let entries = try? JSONDecoder().decode([FirmwareShareProtocol.Entry].self, from: data) else { return (peer.id, nil) }
                    return (peer.id, Dictionary(entries.map { ($0.name, $0.size) }, uniquingKeysWith: { first, _ in first }))
                }
            }
            for await (id, files) in group {
                if let index = peers.firstIndex(where: { $0.id == id }) { peers[index].files = files ?? [:] }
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
                    sendChunks(connection, handle)
                })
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

    nonisolated private static func sendChunks(_ connection: NWConnection, _ handle: FileHandle) {
        guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else {
            try? handle.close()
            return connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
        connection.send(content: chunk, completion: .contentProcessed { error in
            if error != nil { try? handle.close(); connection.cancel() } else { sendChunks(connection, handle) }
        })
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
            peer.files = peers.first { $0.id == id }?.files ?? [:]
            found.append(peer)
        }
        let new = found.contains { peer in !peers.contains { $0.id == peer.id } }
        peers = found.sorted { $0.name < $1.name }
        if new { Task { await refreshLists() } }
    }
}

/// One HTTP request to another Mac over a Bonjour endpoint; the body goes into memory or straight into a file.
final class PeerRequest: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unreachable, notFound, broken
        var errorDescription: String? {
            switch self {
            case .unreachable: String(localized: "Der andere Mac ist nicht erreichbar.")
            case .notFound: String(localized: "Der andere Mac hat die Datei nicht mehr.")
            case .broken: String(localized: "Die Übertragung vom anderen Mac wurde unterbrochen.")
            }
        }
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "OSStudio.PeerRequest")
    private var continuation: CheckedContinuation<Data, Error>?
    private var head = Data()
    private var body = Data()
    private var expected: Int64?
    private var received: Int64 = 0
    private var output: FileHandle?
    private var maxBody = 0
    private var progress: ((Int64, Int64) -> Void)?
    private var lastActivity = Date()

    init(endpoint: NWEndpoint) {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        connection = NWConnection(to: endpoint, using: parameters)
    }

    func cancel() { queue.async { self.complete(.failure(CancellationError())) } }

    /// Runs `GET path`. With `file`, the body is written there and an empty Data returned.
    func run(path: String, to file: URL? = nil, maxBody: Int = 0, progress: ((Int64, Int64) -> Void)? = nil) async throws -> Data {
        if let file {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            output = try FileHandle(forWritingTo: file)
        }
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
                            self.connection.send(content: FirmwareShareProtocol.request(path: path), completion: .contentProcessed { _ in })
                            self.receive()
                        case .failed, .cancelled: self.complete(.failure(Failure.unreachable))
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
            }
            if let expected = self.expected, self.received >= expected { return self.complete(.success(self.body)) }
            if isComplete || error != nil { return self.complete(.failure(Failure.broken)) }
            self.receive()
        }
    }

    private func consume(_ data: Data) throws {
        var data = data
        if expected == nil {
            head.append(data)
            guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
                if head.count > 16_384 { throw Failure.broken }
                return
            }
            guard let parsed = FirmwareShareProtocol.parseResponseHead(String(decoding: head[..<end.lowerBound], as: UTF8.self)) else { throw Failure.broken }
            guard parsed.status == 200 else { throw parsed.status == 404 ? Failure.notFound : Failure.broken }
            guard let length = parsed.length, output != nil || length <= maxBody else { throw Failure.broken }
            expected = length
            data = Data(head[end.upperBound...])
            head = Data()
        }
        guard !data.isEmpty else { return }
        if let output { try output.write(contentsOf: data) } else { body.append(data) }
        received += Int64(data.count)
        progress?(received, expected ?? 0)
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
