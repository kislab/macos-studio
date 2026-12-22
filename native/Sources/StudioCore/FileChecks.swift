import Foundation

public enum Disk {
    /// Usable bytes on the volume that holds `path`, as Finder and the app's own displays count them:
    /// including space macOS frees by itself when it is needed (snapshots, caches, iCloud copies).
    public static func freeBytes(forPath path: String) -> Int64? {
        let immediate = (try? FileManager.default.attributesOfFileSystem(forPath: path)[.systemFreeSize] as? NSNumber)?.int64Value
        let important = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return usable(immediate: immediate, important: important)
    }
    /// The important-usage value is 0 on volumes that do not support it, so the larger value counts.
    public static func usable(immediate: Int64?, important: Int64?) -> Int64? {
        guard let immediate else { return important.flatMap { $0 > 0 ? $0 : nil } }
        return max(immediate, important ?? 0)
    }
    /// Space for an Apple installer: the download plus the unpacked app and a reserve, at least 20 GB.
    /// Data already on the disk from an earlier attempt does not need room again.
    public static func installerNeed(bytes: Double, alreadyLoaded: Int64 = 0) -> Int64 {
        let full = Int64(max(bytes * 2 + 5e9, 20e9))
        return max(0, full - max(0, min(alreadyLoaded, Int64(max(bytes, 0)))))
    }
    /// True when the volume at `path` has room for `need` bytes plus a safety margin.
    public static func hasSpace(forPath path: String, need: Int64, margin: Int64 = 2_000_000_000) -> Bool {
        guard let free = freeBytes(forPath: path) else { return true }   // unknown → don't block
        let (needed, overflow) = need.addingReportingOverflow(margin)
        return overflow ? false : free >= needed
    }
}

/// Result of checking a downloaded file against Apple's published size/checksum.
public enum VerifyResult: Equatable, Sendable {
    case ok
    case missing
    case wrongSize(expected: Int64, actual: Int64)
    case wrongChecksum
    case noReference            // Apple publishes no size/checksum to compare against

    public var isGood: Bool { self == .ok }
}

public enum FileVerify {
    /// Pure comparison used by both the IPSW and installer checks (actual values read elsewhere).
    public static func result(actualSize: Int64?, expectedSize: Int64?, actualSHA1: String?, expectedSHA1: String?) -> VerifyResult {
        guard let actualSize else { return .missing }
        if let expectedSize, expectedSize > 0, actualSize != expectedSize {
            return .wrongSize(expected: expectedSize, actual: actualSize)
        }
        if let expectedSHA1, !expectedSHA1.isEmpty {
            guard let actualSHA1 else { return .noReference }
            return actualSHA1.lowercased() == expectedSHA1.lowercased() ? .ok : .wrongChecksum
        }
        return (expectedSize ?? 0) > 0 ? .ok : .noReference
    }
}
