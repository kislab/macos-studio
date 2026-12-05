import Foundation

/// Whether Apple still signs a firmware (a device only accepts signed versions).
/// Source: ipsw.me's public list per iOS version – the request only carries the version number.
public enum SigningStatus {
    public static func url(version: String) -> URL? {
        guard !version.isEmpty, version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return URL(string: "https://api.ipsw.me/v4/ipsw/" + version)
    }

    /// Parses `/v4/ipsw/<version>` into "identifier|build" → signed.
    public static func parse(_ data: Data) -> [String: Bool] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var result: [String: Bool] = [:]
        for entry in list {
            guard let identifier = entry["identifier"] as? String, let build = entry["buildid"] as? String,
                  let signed = entry["signed"] as? Bool else { continue }
            result[identifier + "|" + build] = signed
        }
        return result
    }

    /// Signed if Apple signs it for any of its devices; nil when the list knows none of them.
    public static func status(devices: [String], build: String, in map: [String: Bool]) -> Bool? {
        let known = devices.compactMap { map[$0 + "|" + build] }
        return known.isEmpty ? nil : known.contains(true)
    }
}
