import AppKit
import Foundation
import Network
import StudioCore

/// "Software-Probleme": the technician's Mac checks the whole macOS of a customer's Mac that is connected by cable.
/// Nothing needs installing on the customer Mac. Over the cable (Thunderbolt/USB bridge) OS Studio serves the small
/// read-only program `checkup.sh`, the customer Mac runs it (by Screen Sharing, SSH or once by hand), it posts the
/// result straight back over the cable, and OS Studio shows it. Only the customer's password is ever needed.
@MainActor final class SoftwareCheckStore: ObservableObject {
    enum Transport: String, CaseIterable, Identifiable {
        case screenSharing, ssh, manual
        var id: String { rawValue }
        var title: String {
            switch self {
            case .screenSharing: return String(localized: "Bildschirmfreigabe")
            case .ssh: return String(localized: "Entfernte Anmeldung (SSH)")
            case .manual: return String(localized: "Kunde startet selbst")
            }
        }
        var hint: String {
            switch self {
            case .screenSharing: return String(localized: "OS Studio öffnet den Bildschirm des Kundenmac und du fügst den Befehl dort ins Terminal ein. Am Kundenmac muss „Bildschirmfreigabe“ an sein.")
            case .ssh: return String(localized: "OS Studio führt den Befehl direkt über das Kabel aus. Am Kundenmac muss „Entfernte Anmeldung“ an sein.")
            case .manual: return String(localized: "Am Kundenmac einmal das Terminal öffnen und den Befehl einfügen. Kein Dienst nötig.")
            }
        }
    }

    enum Phase: Equatable { case idle, waiting, running, done, failed(String) }

    @Published var transport: Transport = .screenSharing
    @Published var phase: Phase = .idle
    @Published var title = ""                       // order number / name
    @Published var peerHost = ""                    // customer Mac address over the cable (for SSH / Screen Sharing)
    @Published var peerUser = NSUserName()
    @Published var cableAddress: String?            // our own address on the cable, for the command the customer runs
    @Published var report: SoftwareReport?
    @Published private(set) var port: UInt16 = 0
    /// Where the finished check was kept in the Werkstatt (its record id), and a short note for the UI.
    @Published private(set) var savedId: String?
    @Published private(set) var saveNote: String?

    private var server: CableServer?
    /// A fresh token per run, so only the command we just handed out may post a result back.
    private var token = ""

    var command: String {
        guard let cableAddress, port != 0 else { return "" }
        let base = "http://\(cableAddress):\(port)/\(token)"
        let order = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let arg = order.isEmpty ? "" : " \"\(order.replacingOccurrences(of: "\"", with: ""))\""
        return "curl -fsSL \(base)/checkup | bash -s -- \(base)\(arg)"
    }

    /// Cable interfaces: a direct Thunderbolt/USB link shows up as a bridge or a self-assigned (169.254) address.
    func cableCandidates() -> [(name: String, address: String)] {
        CableServer.ipv4Interfaces().filter { iface in
            iface.name.hasPrefix("bridge") || iface.name.hasPrefix("en") && iface.address.hasPrefix("169.254.")
                || iface.name.hasPrefix("en")
        }
    }

    func start() {
        token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        report = nil; savedId = nil; saveNote = nil
        guard let script = Bundle.module.url(forResource: "checkup", withExtension: "sh", subdirectory: "Checkup"),
              let data = try? Data(contentsOf: script) else {
            phase = .failed(String(localized: "Das Prüfprogramm fehlt in OS Studio.")); return
        }
        if cableAddress == nil { cableAddress = cableCandidates().first?.address }
        let viewer = Bundle.module.url(forResource: "viewer", withExtension: nil, subdirectory: "Checkup").flatMap { try? Data(contentsOf: $0) }
        let server = CableServer(token: token, script: data, viewer: viewer) { [weak self] report in
            Task { @MainActor in self?.received(report) }
        }
        do {
            port = try server.start()
            self.server = server
            phase = .waiting
        } catch {
            phase = .failed(String(localized: "Der Kabel-Server ließ sich nicht starten: \(error.localizedDescription)"))
        }
    }

    func stop() {
        server?.stop(); server = nil; port = 0
        if case .waiting = phase { phase = .idle }
    }

    private func received(_ report: SoftwareReport) {
        self.report = report
        self.phase = .done
        persist(report)
    }

    /// Keeps the finished check in the Werkstatt (so the finding hangs on the order), if a location is signed in.
    /// Each location sees only its own records. Quiet and best-effort: a failure never disturbs the shown report.
    private func persist(_ report: SoftwareReport) {
        let workshop = WorkshopStore.shared
        guard let client = workshop.client, !workshop.locationId.isEmpty else { return }
        let fields: [String: Any] = [
            "location": workshop.locationId,
            "title": report.title, "machine": report.machine, "serial": report.serial,
            "macos": report.macos, "level": report.level,
            "data": ["facts": report.facts, "results": report.results],
        ]
        Task { @MainActor in
            do {
                let saved: Workshop.RecordID = try await client.save(.softwareChecks, id: "", fields: fields)
                self.savedId = saved.id
                self.saveNote = String(localized: "Im Werkstatt-Konto gespeichert.")
            } catch {
                self.saveNote = String(localized: "Konnte nicht im Werkstatt-Konto gespeichert werden.")
            }
        }
    }

    /// Attaches the customer PDF to the kept record (if the check was saved).
    func attach(pdf url: URL) {
        guard let client = WorkshopStore.shared.client, let id = savedId else { return }
        Task { @MainActor in
            _ = try? await client.attach(.softwareChecks, id: id, field: "report", file: url, as: Workshop.RecordID.self)
        }
    }

    // MARK: launch the chosen way on the customer Mac

    /// Puts the ready command on the clipboard, so it can be pasted into the customer Mac's Terminal.
    func copyCommand() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string)
    }

    /// Opens Apple's Screen Sharing to the customer Mac over the cable; the command is already on the clipboard.
    func openScreenSharing() {
        copyCommand()
        let host = peerHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let url = URL(string: "vnc://\(host)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Runs the command on the customer Mac over SSH in Terminal, so the customer can type the password there.
    func runOverSSH() {
        let host = peerHost.trimmingCharacters(in: .whitespaces)
        let user = peerUser.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !user.isEmpty else { return }
        let ssh = "ssh -o ConnectTimeout=10 \(user)@\(host) '\(command.replacingOccurrences(of: "'", with: "'\\''"))'"
        openInTerminal(ssh)
        phase = .running
    }

    private func openInTerminal(_ shell: String) {
        let script = "tell application \"Terminal\" to do script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"\ntell application \"Terminal\" to activate"
        if let apple = NSAppleScript(source: script) { apple.executeAndReturnError(nil) }
    }
}

/// The decoded result of checkup.sh (same shape as report.json).
struct SoftwareReport: Codable {
    var title = ""
    var machine = ""
    var serial = ""
    var macos = ""
    var started = ""
    var level = "info"
    var facts: [[String]] = []
    var results: [[String]] = []     // [group, level, name, text]

    struct Item: Identifiable { let id = UUID(); let group: String; let level: String; let name: String; let text: String }
    var items: [Item] { results.compactMap { $0.count >= 4 ? Item(group: $0[0], level: $0[1], name: $0[2], text: $0[3]) : nil } }
    var groups: [String] { var seen = Set<String>(); return items.map(\.group).filter { seen.insert($0).inserted } }
}

/// A tiny HTTP server bound to every interface (so it is reachable over the cable). It serves the program at
/// `/checkup/<token>` and accepts the result at `/report/<token>`. The token is new for each run.
final class CableServer: @unchecked Sendable {
    private let token: String
    private let script: Data
    private let viewer: Data?
    private let onReport: (SoftwareReport) -> Void
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "osstudio.cablecheck")

    init(token: String, script: Data, viewer: Data?, onReport: @escaping (SoftwareReport) -> Void) {
        self.token = token; self.script = script; self.viewer = viewer; self.onReport = onReport
    }

    func start() throws -> UInt16 {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.start(queue: queue)
        self.listener = listener
        // wait briefly for the port to be assigned
        for _ in 0..<50 { if let p = listener.port?.rawValue { return p }; usleep(20_000) }
        return listener.port?.rawValue ?? 0
    }

    func stop() { listener?.cancel(); listener = nil }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        readRequest(c, buffer: Data()) { [weak self] head, body in
            guard let self else { return c.cancel() }
            guard let head, let line = head.split(separator: "\r\n").first else { return self.respond(c, 400) }
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else { return self.respond(c, 400) }
            let method = String(parts[0]); let path = String(parts[1])
            let prefix = "/\(self.token)/"
            guard path.hasPrefix(prefix) else { return self.respond(c, 404) }
            let kind = String(path.dropFirst(prefix.count))
            switch (method, kind) {
            case ("GET", "checkup"):
                self.respond(c, 200, body: self.script, type: "text/x-shellscript")
            case ("GET", "viewer"):
                if let viewer = self.viewer { self.respond(c, 200, body: viewer, type: "application/octet-stream") }
                else { self.respond(c, 404) }
            case ("POST", "report"):
                if let report = try? JSONDecoder().decode(SoftwareReport.self, from: body) { self.onReport(report) }
                self.respond(c, 200, body: Data("ok\n".utf8), type: "text/plain")
            default:
                self.respond(c, 404)
            }
        }
    }

    /// Reads the request head and, for a POST, the body named by Content-Length (capped).
    private func readRequest(_ c: NWConnection, buffer: Data, done: @escaping (String?, Data) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let want = Self.contentLength(head)
                let body = buffer[end.upperBound...]
                if body.count >= want || want == 0 { return done(head, Data(body.prefix(want))) }
                return self?.readBody(c, head: head, body: Data(body), want: want, done: done) ?? done(head, Data())
            }
            if complete || error != nil || buffer.count > 32_768 { return done(nil, Data()) }
            self?.readRequest(c, buffer: buffer, done: done)
        }
    }

    private func readBody(_ c: NWConnection, head: String, body: Data, want: Int, done: @escaping (String?, Data) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            var body = body
            if let data { body.append(data) }
            if body.count >= want || complete || error != nil || body.count > 4 << 20 { return done(head, Data(body.prefix(want))) }
            self?.readBody(c, head: head, body: body, want: want, done: done)
        }
    }

    private static func contentLength(_ head: String) -> Int {
        for line in head.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
            return min(Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0, 4 << 20)
        }
        return 0
    }

    private func respond(_ c: NWConnection, _ status: Int, body: Data = Data(), type: String = "text/plain") {
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : status == 404 ? "Not Found" : "Bad Request")\r\nContent-Length: \(body.count)\r\nContent-Type: \(type)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }

    /// All IPv4 addresses by interface name (no loopback), for finding the cable link.
    static func ipv4Interfaces() -> [(name: String, address: String)] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let name = String(cString: cur.pointee.ifa_name)
                    let ip = String(cString: host)
                    if !ip.hasPrefix("127.") { out.append((name, ip)) }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return out
    }
}
