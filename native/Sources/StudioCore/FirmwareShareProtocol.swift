import Foundation

/// Tiny read-only HTTP protocol that lets OS Studio on several Macs in the same network share IPSW files:
/// `GET /list` returns the complete IPSW files in the firmware folder, `GET /ipsw/<name>` streams one of them.
/// Nothing else is served, and every copy is checked against Apple's SHA-1 before it is used.
public enum FirmwareShareProtocol {
    public static let serviceType = "_osstudio-fw._tcp"

    /// One shared file.
    public struct Entry: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int64
        public init(name: String, size: Int64) { self.name = name; self.size = size }
    }

    /// One shared macOS installer app; `size` is the sum of its regular files (as `LocalInstaller.inspect` counts).
    public struct InstallerEntry: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int64
        public init(name: String, size: Int64) { self.name = name; self.size = size }
    }

    public enum Request: Equatable, Sendable { case list, file(String), installers, installer(String), notFound }

    /// Only "Install ….app" bundle names: no folders, no hidden names, no control characters.
    public static func isInstallerName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255
            && name.hasPrefix("Install ") && name.lowercased().hasSuffix(".app")
            && !name.contains("/") && !name.contains("\\") && !name.contains("..")
            && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    /// Only plain IPSW file names: no folders, no hidden files, no control characters.
    public static func isSharable(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255
            && name.lowercased().hasSuffix(".ipsw")
            && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\\") && !name.contains("..")
            && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    /// Parses the request line ("GET /ipsw/x.ipsw HTTP/1.1"). nil for anything that is not HTTP/1.x.
    public static func parseRequest(_ head: String) -> (method: String, request: Request)? {
        guard let line = head.components(separatedBy: "\r\n").first else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        let method = String(parts[0]), path = String(parts[1])
        guard method == "GET" || method == "HEAD" else { return (method, .notFound) }
        if path == "/list" { return (method, .list) }
        if path == "/installers" { return (method, .installers) }
        if path.hasPrefix("/installer/"), let name = String(path.dropFirst(11)).removingPercentEncoding, isInstallerName(name) {
            return (method, .installer(name))
        }
        if path.hasPrefix("/ipsw/"), let name = String(path.dropFirst(6)).removingPercentEncoding, isSharable(name) {
            return (method, .file(name))
        }
        return (method, .notFound)
    }

    public static func path(for name: String) -> String { "/ipsw/" + escaped(name) }
    public static func path(forInstaller name: String) -> String { "/installer/" + escaped(name) }

    private static func escaped(_ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    public static func request(method: String = "GET", path: String, from client: String? = nil) -> Data {
        let name = client.map { "X-OS-Studio-Name: \(cleanName($0))\r\n" } ?? ""
        return Data("\(method) \(path) HTTP/1.1\r\nHost: os-studio\r\nUser-Agent: OS-Studio\r\n\(name)Connection: close\r\n\r\n".utf8)
    }

    /// The asking Mac's name (shown on the sharing Mac); nil when missing or empty.
    public static func clientName(in head: String) -> String? {
        header("X-OS-Studio-Name", in: head).map(cleanName).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A Mac name safe for one header line: no control characters, at most 64 characters.
    public static func cleanName(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }).prefix(64))
            .trimmingCharacters(in: .whitespaces)
    }

    public static func responseHead(status: Int, length: Int64, type: String = "application/octet-stream") -> Data {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        return Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n".utf8)
    }

    /// Head for a stream whose length is not known in advance (a tar of an installer app):
    /// the body ends when the connection closes, `X-Content-Size` is the size of the files inside.
    public static func streamHead(contentSize: Int64) -> Data {
        Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-tar\r\nX-Content-Size: \(contentSize)\r\nConnection: close\r\n\r\n".utf8)
    }

    /// Value of one header line, case-insensitive.
    public static func header(_ name: String, in head: String) -> String? {
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() {
                return pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Status and Content-Length of a response head.
    public static func parseResponseHead(_ head: String) -> (status: Int, length: Int64?)? {
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first?.split(separator: " "), first.count >= 2,
              first[0].hasPrefix("HTTP/1."), let status = Int(first[1]) else { return nil }
        var length: Int64?
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                length = Int64(pair[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return (status, length)
    }

    /// Complete IPSW files directly in `folder` (no ".download" leftovers, no links leading elsewhere).
    public static func entries(in folder: URL) -> [Entry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.compactMap { url in
            guard isSharable(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0 else { return nil }
            return Entry(name: url.lastPathComponent, size: Int64(size))
        }
        .sorted { $0.name < $1.name }
    }

    /// The file for a request, only when it is one of `entries(in:)`.
    public static func file(named name: String, in folder: URL) -> (url: URL, size: Int64)? {
        guard isSharable(name), let entry = entries(in: folder).first(where: { $0.name == name }) else { return nil }
        return (folder.appendingPathComponent(entry.name), entry.size)
    }
}
