import CryptoKit
import Foundation

/// SystemRescue: free Linux rescue system for Intel Macs and PCs, offered as an alternative download.
/// Version and checksum come from system-rescue.org, the image from the project's download server.
public struct SystemRescue: Equatable, Sendable {
    public let version: String
    public let sha256: String?
    public let bytes: Int64?
    public init(version: String, sha256: String?, bytes: Int64?) {
        self.version = version; self.sha256 = sha256; self.bytes = bytes
    }

    /// Used when the project's website cannot be read.
    public static let fallback = SystemRescue(version: "13.04", sha256: "0bceef177de6a39b7088a2625ab9100b953470d02948a03fe81f5ee9dba68938", bytes: 1_451_065_344)
    public static let page = URL(string: "https://www.system-rescue.org/Download/")!

    public var fileName: String { "systemrescue-\(version)-amd64.iso" }
    public var url: URL { URL(string: "https://fastly-cdn.system-rescue.org/releases/\(version)/\(fileName)")! }
    public var checksumURL: URL { URL(string: "https://www.system-rescue.org/releases/\(version)/\(fileName).sha256")! }

    /// Newest version linked on the download page.
    public static func newestVersion(html: String) -> String? {
        let regex = try! NSRegularExpression(pattern: #"/releases/(\d{1,3}(?:\.\d{1,3}){1,2})/systemrescue-(\d{1,3}(?:\.\d{1,3}){1,2})-amd64\.iso""#)
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            .map { (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2))) }
            .filter { $0.0 == $0.1 }.map(\.0)
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
    }
    /// Checksum from a "<sha256> *<file>" line, only when it belongs to `fileName`.
    public static func checksum(text: String, fileName: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, parts[1].drop(while: { $0 == "*" }) == fileName else { continue }
            let hash = parts[0].lowercased()
            if hash.count == 64, hash.allSatisfy(\.isHexDigit) { return hash }
        }
        return nil
    }
    /// SHA-256 of a large file, read in pieces.
    public static func sha256(of file: URL, progress: (Double) -> Void = { _ in }) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let total = Double(try handle.seekToEnd()); try handle.seek(toOffset: 0)
        var hasher = SHA256(), done = 0.0
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 8 << 20), !data.isEmpty else { return false }
            hasher.update(data: data); done += Double(data.count); progress(done / max(total, 1)); return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
