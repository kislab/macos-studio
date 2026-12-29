import Foundation

/// Shared workshop database (PocketBase on the user's own server): loaner devices with documents
/// and team notes. Models mirror the server's collections; `Workshop.Client` talks to its REST API.
public enum Workshop {
    // MARK: Records

    /// Replacement device lent to a customer, with the signed loan agreement or handover form attached.
    public struct Loaner: Codable, Identifiable, Equatable, Sendable {
        public var id: String
        public var collectionId: String
        public var device: String
        public var serial: String
        public var serviceNumber: String
        public var borrowerName: String
        public var borrowerPhone: String
        public var lentAt: Date?
        public var dueAt: Date?
        public var returnedAt: Date?
        /// Stored file names of the attached documents.
        public var documents: [String]
        public var note: String
        public var locationId: String

        public init(id: String = "", collectionId: String = "", device: String = "", serial: String = "", serviceNumber: String = "", borrowerName: String = "",
                    borrowerPhone: String = "", lentAt: Date? = Date(), dueAt: Date? = nil, returnedAt: Date? = nil, documents: [String] = [], note: String = "", locationId: String = "") {
            self.id = id; self.collectionId = collectionId; self.device = device; self.serial = serial; self.serviceNumber = serviceNumber; self.borrowerName = borrowerName
            self.borrowerPhone = borrowerPhone; self.lentAt = lentAt; self.dueAt = dueAt; self.returnedAt = returnedAt
            self.documents = documents; self.note = note; self.locationId = locationId
        }
        enum CodingKeys: String, CodingKey {
            case locationId = "location"
            case id, collectionId, device, serial, serviceNumber = "service_number", borrowerName = "borrower_name", borrowerPhone = "borrower_phone"
            case lentAt = "lent_at", dueAt = "due_at", returnedAt = "returned_at", documents = "document", note
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            collectionId = c.string(.collectionId); device = c.string(.device); serial = c.string(.serial); serviceNumber = c.string(.serviceNumber)
            borrowerName = c.string(.borrowerName); borrowerPhone = c.string(.borrowerPhone); note = c.string(.note); locationId = c.string(.locationId)
            lentAt = Workshop.date(c.string(.lentAt)); dueAt = Workshop.date(c.string(.dueAt)); returnedAt = Workshop.date(c.string(.returnedAt))
            // A single-file field comes back as a string, a multi-file field as a list.
            if let list = try? c.decode([String].self, forKey: .documents) { documents = list }
            else { documents = [c.string(.documents)].filter { !$0.isEmpty } }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id); try c.encode(device, forKey: .device); try c.encode(documents, forKey: .documents)
        }
        public var isOpen: Bool { returnedAt == nil }
        /// Overdue from the day after the due date on, while the device is still out.
        public func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
            guard isOpen, let dueAt else { return false }
            return calendar.startOfDay(for: now) > calendar.startOfDay(for: dueAt)
        }
        public var fields: [String: Any] {
            ["device": device.trimmed, "serial": serial.trimmed, "service_number": serviceNumber.trimmed, "borrower_name": borrowerName.trimmed, "borrower_phone": borrowerPhone.trimmed,
             "lent_at": Workshop.string(lentAt), "due_at": Workshop.string(dueAt), "returned_at": Workshop.string(returnedAt), "note": note.trimmed]
        }
    }

    /// Team knowledge: a tip for a model or a restore error code.
    public struct Note: Codable, Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var body: String
        public var model: String
        public var errorCode: String
        public var author: String
        public var updated: Date?
        public var locationId: String

        public init(id: String = "", title: String = "", body: String = "", model: String = "", errorCode: String = "", author: String = "", updated: Date? = nil, locationId: String = "") {
            self.locationId = locationId
            self.id = id; self.title = title; self.body = body; self.model = model; self.errorCode = errorCode; self.author = author; self.updated = updated
        }
        enum CodingKeys: String, CodingKey { case id, title, body, model, errorCode = "error_code", author, updated, locationId = "location" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = c.string(.title); body = c.string(.body); model = c.string(.model)
            errorCode = c.string(.errorCode); author = c.string(.author); updated = Workshop.date(c.string(.updated))
            locationId = c.string(.locationId)
        }
        public var fields: [String: Any] {
            ["title": title.trimmed, "body": body.trimmed, "model": model.trimmed, "error_code": errorCode.trimmed, "author": author.trimmed]
        }
        /// Search over title, text, model and error code.
        public func matches(_ query: String) -> Bool {
            let q = query.trimmed
            guard !q.isEmpty else { return true }
            return [title, body, model, errorCode].contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    /// "Software-Probleme": the macOS checkup of a customer Mac. The customer runs a short script that registers a
    /// WAITING record here (no location) and waits; a location takes it, picks the modules and starts it; the script
    /// posts the result and finishes. `state`: waiting → running → done → ended. `tests`: "1,4,6" or "all".
    public struct SoftwareCheck: Codable, Identifiable, Equatable, Sendable {
        public var id: String
        public var collectionId: String
        public var state: String
        public var tests: String
        public var title: String
        public var machine: String
        public var serial: String
        public var macos: String
        public var level: String
        public var facts: [[String]]
        public var results: [[String]]     // [group, level, name, text]
        public var documents: [String]     // attached customer PDF(s)
        public var created: Date?
        public var locationId: String

        public var isFree: Bool { locationId.isEmpty }
        public var isWaiting: Bool { state == "waiting" }
        public var isRunning: Bool { state == "running" }
        public var isDone: Bool { state == "done" || state == "ended" }
        public var isEnded: Bool { state == "ended" }

        enum CodingKeys: String, CodingKey {
            case id, collectionId, state, tests, title, machine, serial, macos, level, data, created
            case documents = "report", locationId = "location"
        }
        struct Payload: Codable { var facts: [[String]] = []; var results: [[String]] = [] }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            collectionId = c.string(.collectionId); state = c.string(.state); tests = c.string(.tests); title = c.string(.title)
            machine = c.string(.machine); serial = c.string(.serial); macos = c.string(.macos); level = c.string(.level)
            locationId = c.string(.locationId); created = Workshop.date(c.string(.created))
            let data = (try? c.decode(Payload.self, forKey: .data)) ?? Payload()
            facts = data.facts; results = data.results
            if let list = try? c.decode([String].self, forKey: .documents) { documents = list }
            else { documents = [c.string(.documents)].filter { !$0.isEmpty } }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
        }
    }

    // MARK: Helpers

    /// Same iPhone model, ignoring case, spaces and extras: "iPhone 13 Pro" = "13 Pro" = "Apple iPhone13 pro" = "iPhone 13 Pro (A2638)".
    public static func sameModel(_ a: String, _ b: String) -> Bool {
        let key = { (s: String) -> String in
            var t = s.lowercased().replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            for word in ["apple", "iphone"] { t = t.replacingOccurrences(of: word, with: "") }
            return t.filter { $0.isLetter || $0.isNumber }
        }
        return !key(a).isEmpty && key(a) == key(b)
    }
    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS'Z'"
        return f
    }
    /// PocketBase date ("2026-12-09 14:30:00.000Z"); empty means not set.
    public static func date(_ text: String) -> Date? {
        let t = text.trimmed
        guard !t.isEmpty else { return nil }
        let f = formatter()
        if let d = f.date(from: t) { return d }
        f.dateFormat = "yyyy-MM-dd HH:mm:ss'Z'"
        return f.date(from: t)
    }
    public static func string(_ date: Date?) -> String { date.map { formatter().string(from: $0) } ?? "" }

    /// "100.1.2.3:8095" → "http://100.1.2.3:8095"; no trailing slash, no path.
    /// The shop's own server (via Cloudflare) – preset, so a Mac only needs user and password.
    public static let defaultServer = "werkstatt.kseitz.com"
    /// How a location account is shown: "nuernberg@kseitz.com" / "nuernberg" → "Nürnberg", "erlangen" → "Erlangen".
    public static func locationDisplayName(_ name: String) -> String {
        var text = name.trimmed
        if let at = text.firstIndex(of: "@") { text = String(text[..<at]) }
        let known = ["nuernberg": "Nürnberg", "nurnberg": "Nürnberg", "fuerth": "Fürth", "muenchen": "München"]
        if let fixed = known[text.lowercased()] { return fixed }
        guard let first = text.first else { return name }
        return first.uppercased() + text.dropFirst()
    }

    /// Accounts are "<location>@kseitz.com"; typing just the location ("Nürnberg") is enough.
    public static let accountDomain = "kseitz.com"

    /// Login identity from what was typed: a full email stays as it is, a bare user name
    /// ("Erlangen", "Nürnberg") becomes "erlangen@kseitz.com" / "nuernberg@kseitz.com".
    public static func loginIdentity(_ user: String) -> String {
        let t = user.trimmed
        guard !t.isEmpty, !t.contains("@") else { return t }
        var name = t.lowercased()
        for (umlaut, plain) in [("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")] { name = name.replacingOccurrences(of: umlaut, with: plain) }
        name = name.filter { !$0.isWhitespace }
        return name + "@" + accountDomain
    }

    public static func serverURL(_ text: String) -> URL? {
        var t = text.trimmed
        while t.hasSuffix("/") { t.removeLast() }
        guard !t.isEmpty else { return nil }
        if !t.contains("://") {
            guard !t.lowercased().hasPrefix("http:"), !t.lowercased().hasPrefix("https:") else { return nil }
            // A plain domain (werkstatt.example.com) goes through Cloudflare/HTTPS; an IP, a port,
            // localhost or a .local name is a server in the shop network or via Tailscale (HTTP).
            let local = URL(string: "http://" + t).map { url -> Bool in
                let host = (url.host ?? "").lowercased()
                return url.port != nil || host == "localhost" || host.hasSuffix(".local") || !host.contains(".")
                    || host.allSatisfy { $0.isNumber || $0 == "." } || host.contains(":")
            } ?? true
            t = (local ? "http://" : "https://") + t
        }
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.path.isEmpty || url.path == "/" else { return nil }
        return url
    }

    /// Message from a PocketBase error body (`{"message": …}`), else nil.
    public static func errorMessage(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var text = (json["message"] as? String)?.trimmed ?? ""
        if let fields = json["data"] as? [String: Any] {
            let details = fields.sorted { $0.key < $1.key }.compactMap { key, value -> String? in
                guard let message = (value as? [String: Any])?["message"] as? String else { return nil }
                return "\(key): \(message)"
            }
            if !details.isEmpty { text += (text.isEmpty ? "" : " ") + details.joined(separator: "; ") }
        }
        return text.isEmpty ? nil : text
    }

    /// multipart/form-data body with one file part.
    public static func multipart(field: String, fileName: String, mimeType: String, data: Data, boundary: String) -> Data {
        let safeName = fileName.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(safeName)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
    public static func mimeType(for fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "pdf": "application/pdf"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "heic": "image/heic"
        default: "application/octet-stream"
        }
    }

    public enum Collection: String, Sendable {
        case loaners, notes = "team_notes"
        /// What each shop Mac is doing (overview page); every location reads all, writes its own.
        case macStatus = "mac_status"
        /// Data rescue: reports from the rescue sticks and the sticks' own logins.
        case rescues = "rescue_jobs", rescueSticks = "rescue_sticks"
        /// Reports of the stick's other tools: hardware test, cloning, erasing, virus scan, Windows help, device profile.
        case checks = "rescue_checks"
        /// "Software-Probleme": the macOS checkup of a customer Mac, kept at the order (one PDF may be attached).
        case softwareChecks = "software_checks"
        /// Remote rescue: computers started from a stick, and orders to them.
        case rescueMachines = "rescue_machines", rescueCommands = "rescue_commands"
    }

    /// Any saved record, when only its id matters.
    public struct RecordID: Decodable, Sendable { public var id: String }

    /// What one Mac reports for the overview page.
    public struct MacJob: Codable, Equatable, Sendable {
        public var title: String
        public var detail: String
        /// 0…1, nil = running without a known percentage.
        public var progress: Double?
        public var started: String
        public init(title: String, detail: String = "", progress: Double? = nil, started: Date = Date()) {
            self.title = title; self.detail = detail
            self.progress = progress.map { ($0 * 1000).rounded() / 1000 }
            self.started = Workshop.isoString(started)
        }
    }
    public struct MacRecent: Codable, Equatable, Sendable {
        public var title: String
        public var success: Bool
        public var date: String
        public init(title: String, success: Bool, date: Date) { self.title = title; self.success = success; self.date = Workshop.isoString(date) }
    }
    public static func isoString(_ date: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    public enum Failure: LocalizedError, Equatable {
        case http(Int, String?)
        case invalidResponse
        public var errorDescription: String? {
            switch self {
            case .http(let status, let message): message.map { "\($0) (HTTP \(status))" } ?? "HTTP \(status)"
            case .invalidResponse: "Invalid server response"
            }
        }
        public var isUnauthorized: Bool { if case .http(let s, _) = self { return s == 401 || s == 403 }; return false }
    }

    /// Signed-in location account.
    public struct Account: Equatable, Sendable {
        public let token: String
        public let id: String
        public let name: String
        public init(token: String, id: String, name: String) { self.token = token; self.id = id; self.name = name }
    }

    struct ListPage<T: Decodable>: Decodable { let items: [T]; let totalPages: Int }

    // MARK: Client

    /// REST client for one PocketBase server, signed in as a `users` record.
    public struct Client: Sendable {
        public let server: URL
        public var token: String?

        public init(server: URL, token: String? = nil) { self.server = server; self.token = token }

        private static let session: URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 300
            return URLSession(configuration: config)
        }()

        public func url(_ path: String, query: [URLQueryItem] = []) -> URL {
            var components = URLComponents(url: server, resolvingAgainstBaseURL: false)!
            components.path = path
            components.queryItems = query.isEmpty ? nil : query
            return components.url!
        }

        private func send(_ method: String, _ url: URL, json: [String: Any]? = nil, body: Data? = nil, contentType: String? = nil) async throws -> Data {
            var request = URLRequest(url: url)
            request.httpMethod = method
            if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
            if let json {
                request.httpBody = try JSONSerialization.data(withJSONObject: json)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else if let body {
                request.httpBody = body
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode, Workshop.errorMessage(data)) }
            return data
        }

        public func health() async throws {
            _ = try await send("GET", url("/api/health"))
        }

        /// Signs in a location account (`users`); returns its token, name and id.
        public func login(email: String, password: String) async throws -> Account {
            let data = try await send("POST", url("/api/collections/users/auth-with-password"), json: ["identity": email.trimmed, "password": password])
            return try Self.auth(data)
        }
        /// New token for a still valid one (keeps a Mac signed in while it is used).
        public func refresh() async throws -> Account {
            try Self.auth(try await send("POST", url("/api/collections/users/auth-refresh")))
        }
        public static func auth(_ data: Data) throws -> Account {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let token = json["token"] as? String, !token.isEmpty,
                  let record = json["record"] as? [String: Any], let id = record["id"] as? String, !id.isEmpty
            else { throw Failure.invalidResponse }
            let name = (record["name"] as? String)?.trimmed ?? ""
            return Account(token: token, id: id, name: name.isEmpty ? (record["email"] as? String ?? "") : name)
        }

        /// All records of a collection (pages of 500).
        public func list<T: Decodable>(_ collection: Collection, sort: String, as type: T.Type = T.self) async throws -> [T] {
            var all: [T] = []
            var page = 1
            while true {
                let data = try await send("GET", url("/api/collections/\(collection.rawValue)/records",
                                                       query: [.init(name: "page", value: "\(page)"), .init(name: "perPage", value: "500"),
                                                               .init(name: "sort", value: sort), .init(name: "skipTotal", value: "0")]))
                let result = try JSONDecoder().decode(ListPage<T>.self, from: data)
                all += result.items
                if page >= result.totalPages || result.items.isEmpty { return all }
                page += 1
            }
        }
        /// Creates (empty id) or updates a record; returns the saved record.
        public func save<T: Decodable>(_ collection: Collection, id: String, fields: [String: Any], as type: T.Type = T.self) async throws -> T {
            let path = "/api/collections/\(collection.rawValue)/records" + (id.isEmpty ? "" : "/\(id)")
            let data = try await send(id.isEmpty ? "POST" : "PATCH", url(path), json: fields)
            return try JSONDecoder().decode(T.self, from: data)
        }
        /// First records matching a PocketBase filter.
        public func find<T: Decodable>(_ collection: Collection, filter: String, as type: T.Type = T.self) async throws -> [T] {
            let data = try await send("GET", url("/api/collections/\(collection.rawValue)/records",
                                                   query: [.init(name: "filter", value: filter), .init(name: "perPage", value: "20"),
                                                           .init(name: "sort", value: "-created"), .init(name: "skipTotal", value: "1")]))
            return try JSONDecoder().decode(ListPage<T>.self, from: data).items
        }
        public func delete(_ collection: Collection, id: String) async throws {
            _ = try await send("DELETE", url("/api/collections/\(collection.rawValue)/records/\(id)"))
        }
        /// Adds a file to a multi-file field (`field+`).
        public func attach<T: Decodable>(_ collection: Collection, id: String, field: String, file: URL, as type: T.Type = T.self) async throws -> T {
            let data = try Data(contentsOf: file)
            let boundary = "OSStudio-\(UUID().uuidString)"
            let body = Workshop.multipart(field: field + "+", fileName: file.lastPathComponent, mimeType: Workshop.mimeType(for: file.lastPathComponent), data: data, boundary: boundary)
            let saved = try await send("PATCH", url("/api/collections/\(collection.rawValue)/records/\(id)"), body: body, contentType: "multipart/form-data; boundary=\(boundary)")
            return try JSONDecoder().decode(T.self, from: saved)
        }
        /// Removes one stored file from a multi-file field (`field-`).
        public func detach<T: Decodable>(_ collection: Collection, id: String, field: String, fileName: String, as type: T.Type = T.self) async throws -> T {
            let data = try await send("PATCH", url("/api/collections/\(collection.rawValue)/records/\(id)"), json: [field + "-": [fileName]])
            return try JSONDecoder().decode(T.self, from: data)
        }
        /// Downloads a stored file (with a short-lived file token, so protected files work too).
        public func download(collectionId: String, recordId: String, fileName: String) async throws -> Data {
            var query: [URLQueryItem] = []
            if token != nil, let json = try? JSONSerialization.jsonObject(with: try await send("POST", url("/api/files/token"))) as? [String: Any],
               let fileToken = json["token"] as? String {
                query.append(.init(name: "token", value: fileToken))
            }
            return try await send("GET", url("/api/files/\(collectionId)/\(recordId)/\(fileName)", query: query))
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
private extension KeyedDecodingContainer {
    func string(_ key: Key) -> String { ((try? decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
    func int(_ key: Key) -> Int {
        if let i = (try? decodeIfPresent(Int.self, forKey: key)) ?? nil { return i }
        if let d = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil { return Int(d) }
        return 0
    }
}
