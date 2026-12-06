import Foundation

/// One finished task in the history ("Verlauf"): what was done, when, and whether it worked.
public struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case macOS, usb, firmware, flash, repair, tweaks, report
    }
    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var title: String
    public var detail: String
    public var success: Bool

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, title: String, detail: String = "", success: Bool) {
        self.id = id; self.date = date; self.kind = kind; self.title = title; self.detail = detail; self.success = success
    }
}

public enum HistoryLog {
    /// Oldest entries are dropped beyond this many.
    public static let limit = 500

    /// Newest first, capped at `limit`.
    public static func adding(_ entry: HistoryEntry, to list: [HistoryEntry]) -> [HistoryEntry] {
        Array(([entry] + list).sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Work done on one iPhone/iPad: entries whose detail names this ECID ("ECID 0x… · …").
    public static func entries(forECID ecid: String, in list: [HistoryEntry]) -> [HistoryEntry] {
        guard !ecid.isEmpty else { return [] }
        let tag = "ECID \(ecid)"
        return list.filter { entry in
            guard let range = entry.detail.range(of: tag) else { return false }
            // Whole ID only: "ECID 0x12" must not match "ECID 0x123".
            return range.upperBound == entry.detail.endIndex || !entry.detail[range.upperBound].isHexDigit
        }
    }

    public static func encode(_ list: [HistoryEntry]) -> Data? {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(list)
    }
    /// Unreadable data gives an empty history instead of an error.
    public static func decode(_ data: Data?) -> [HistoryEntry] {
        guard let data else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([HistoryEntry].self, from: data)) ?? []).sorted { $0.date > $1.date }
    }

    /// Semicolon-separated table (opens directly in Excel and Numbers), UTF-8 with BOM.
    public static func csv(_ list: [HistoryEntry], header: [String], kindName: (HistoryEntry.Kind) -> String,
                           resultName: (Bool) -> String, date: (Date) -> String) -> String {
        let rows = [header] + list.map { [date($0.date), kindName($0.kind), $0.title, $0.detail, resultName($0.success)] }
        return "\u{FEFF}" + rows.map { $0.map(field).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
    }
    static func field(_ value: String) -> String {
        // A leading =, +, - or @ would run as a formula in spreadsheet apps.
        var text = value
        if let first = text.first, "=+-@".contains(first) { text = "'" + text }
        guard text.contains(where: { ";\"\n\r".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Automatic continuation of a download after a short network drop (Wi-Fi change, router restart, …).
public enum DownloadRetry {
    /// Seconds to wait before each new attempt; its count is the number of automatic retries.
    public static let delays: [Int] = [5, 15, 30, 60, 60]

    /// Errors that usually go away by themselves. Anything else (HTTP errors, full disk, cancel) is not retried.
    public static func isTransient(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }
}
