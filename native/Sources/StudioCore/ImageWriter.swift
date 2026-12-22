import Foundation

/// A whole external USB drive as a target for a disk image; also drives without any readable volume.
public struct ImageTarget: Identifiable, Equatable, Sendable {
    public struct Volume: Equatable, Sendable {
        public let identifier: String, name: String, mount: String, uuid: String
        public init(identifier: String, name: String, mount: String, uuid: String) {
            self.identifier = identifier; self.name = name; self.mount = mount; self.uuid = uuid
        }
    }
    public var id: String { identifier }
    public let identifier: String
    public let media: String
    public let bytes: Int64
    /// USB port path reported by macOS: a drive plugged in elsewhere is another target.
    public let port: String
    public let volumes: [Volume]
    public init(identifier: String, media: String, bytes: Int64, port: String, volumes: [Volume]) {
        self.identifier = identifier; self.media = media; self.bytes = bytes; self.port = port; self.volumes = volumes
    }
    public var title: String {
        let names = volumes.map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? (media.isEmpty ? identifier : media) : names.joined(separator: ", ")
    }

    /// Only whole, physical, writable USB drives outside the Mac, and never the one macOS is running from.
    public static func validated(_ info: [String: Any], volumes: [Volume]) -> ImageTarget? {
        guard info["Internal"] as? Bool == false, info["WholeDisk"] as? Bool == true,
              info["BusProtocol"] as? String == "USB", info["VirtualOrPhysical"] as? String == "Physical",
              info["WritableMedia"] as? Bool == true,
              let identifier = info["DeviceIdentifier"] as? String, identifier.range(of: #"^disk\d+$"#, options: .regularExpression) != nil,
              let size = (info["Size"] as? NSNumber)?.int64Value, size > 0,
              !volumes.contains(where: { $0.mount == "/" || $0.mount.hasPrefix("/System/") }) else { return nil }
        return ImageTarget(identifier: identifier, media: info["MediaName"] as? String ?? "", bytes: size,
                           port: info["DeviceTreePath"] as? String ?? "", volumes: volumes)
    }
    /// Volumes per whole disk from `diskutil list -plist external`; APFS volumes are assigned to the drive that holds them.
    public static func volumes(list: [String: Any]) -> [String: [Volume]] {
        var result: [String: [Volume]] = [:]
        func volume(_ item: [String: Any]) -> Volume? {
            guard let id = item["DeviceIdentifier"] as? String else { return nil }
            let name = item["VolumeName"] as? String ?? "", uuid = item["VolumeUUID"] as? String ?? ""
            guard !name.isEmpty || !uuid.isEmpty, name != "EFI" else { return nil }
            return Volume(identifier: id, name: name, mount: item["MountPoint"] as? String ?? "", uuid: uuid)
        }
        for disk in list["AllDisksAndPartitions"] as? [[String: Any]] ?? [] {
            guard let id = disk["DeviceIdentifier"] as? String else { continue }
            if let stores = disk["APFSPhysicalStores"] as? [[String: Any]] {
                let found = (disk["APFSVolumes"] as? [[String: Any]] ?? []).compactMap(volume)
                for store in stores {
                    guard let part = store["DeviceIdentifier"] as? String,
                          let range = part.range(of: #"^disk\d+"#, options: .regularExpression) else { continue }
                    result[String(part[range]), default: []] += found
                }
            } else {
                // A drive without a partition map carries its volume directly.
                result[id, default: []] += ([disk] + (disk["Partitions"] as? [[String: Any]] ?? [])).compactMap(volume)
            }
        }
        return result
    }
    /// Shell condition checked as root right before writing: same drive, same port, same volumes.
    public var safetyCheck: String {
        func equals(_ id: String, _ key: String, _ value: String) -> String {
            "test \"$(/usr/sbin/diskutil info -plist " + shellQuote(id) + " | /usr/bin/plutil -extract " + key + " raw -o - -)\" = " + shellQuote(value)
        }
        var checks = [equals(identifier, "Internal", "false"), equals(identifier, "WholeDisk", "true"),
                      equals(identifier, "BusProtocol", "USB"), equals(identifier, "Size", String(bytes)),
                      equals(identifier, "MediaName", media)]
        if !port.isEmpty { checks.append(equals(identifier, "DeviceTreePath", port)) }
        checks += volumes.filter { !$0.uuid.isEmpty }.map { equals($0.identifier, "VolumeUUID", $0.uuid) }
        return checks.joined(separator: " && ")
    }
}

public enum ImageWriter {
    public static let writeMarker = "▸ Abbild wird geschrieben"
    public static let verifyMarker = "▸ USB-Stick wird geprüft"
    public static let doneMarker = "▸ USB-Stick stimmt mit dem Abbild überein"
    public static let busyExit: Int32 = 5
    public static let mismatchExit: Int32 = 6

    /// Root command: verify target → stop if cancelled → unmount → probe access without changing anything
    /// → write → read everything back and compare the SHA-256 → eject.
    public static func rootCommand(job: TerminalJob, target: ImageTarget, image: String, bytes: Int64, sha256: String, safety: String? = nil) -> String {
        let cancel = shellQuote(job.cancelFile.path), hash = shellQuote(job.directory.appendingPathComponent("readback").path)
        let device = "/dev/r" + target.identifier
        let blocks = (bytes + (4 << 20) - 1) / (4 << 20)
        func wait(_ marker: String) -> [String] {
            ["pid=$!",
             "while /bin/kill -0 \"$pid\" 2>/dev/null; do",
             "  if [ -e " + cancel + " ]; then echo; echo " + shellQuote(USBProgress.cancelMarker) + "; /usr/bin/pkill -TERM -P \"$pid\"; /bin/kill -TERM \"$pid\" 2>/dev/null; wait \"$pid\"; exit \(TerminalJob.cancelledExit); fi",
             "  sleep 1",
             "done",
             "wait \"$pid\""]
        }
        var lines = [
            "echo " + shellQuote(USBProgress.checkMarker),
            "if ! { " + (safety ?? target.safetyCheck) + "; }; then echo 'Das Ziel-Laufwerk hat sich geändert. Abbruch ohne Änderung.'; exit \(TerminalJob.targetChangedExit); fi",
            "if [ -e " + cancel + " ]; then echo " + shellQuote(USBProgress.cancelMarker) + "; exit \(TerminalJob.cancelledExit); fi",
            "if ! /usr/sbin/diskutil unmountDisk " + shellQuote(target.identifier) + "; then exit \(busyExit); fi",
            "if ! /bin/dd if=/dev/null of=" + device + " bs=512 2>/dev/null; then echo " + shellQuote(USBProgress.noAccessMarker) + "; exit \(TerminalJob.noWriteAccessExit); fi",
            "echo " + shellQuote(writeMarker),
            "/bin/dd if=" + shellQuote(image) + " of=" + device + " bs=4m status=progress &"
        ]
        lines += wait(writeMarker)
        lines += ["code=$?", "if [ \"$code\" -ne 0 ]; then exit 1; fi", "/bin/sync",
                  "echo; echo " + shellQuote(verifyMarker),
                  "( /bin/dd if=" + device + " bs=4m count=\(blocks) status=progress | /usr/bin/head -c \(bytes) | /usr/bin/shasum -a 256 > " + hash + " ) &"]
        lines += wait(verifyMarker)
        lines += ["echo",
                  "read -r actual rest < " + hash,
                  "if [ \"$actual\" != " + shellQuote(sha256.lowercased()) + " ]; then echo 'Der USB-Stick stimmt nicht mit dem Abbild überein.'; exit \(mismatchExit); fi",
                  "echo " + shellQuote(doneMarker),
                  "/usr/sbin/diskutil eject " + shellQuote(target.identifier) + " || true",
                  "exit 0"]
        return lines.joined(separator: "\n")
    }

    /// Step and overall percentage: writing counts as 0–60 %, reading back as 60–100 %.
    public static func parse(_ log: String, bytes: Int64) -> USBProgress? {
        let text = USBProgress.clean(log)
        func share(after marker: String) -> Double? {
            guard let range = text.range(of: marker, options: .backwards) else { return nil }
            let tail = String(text[range.upperBound...]), ns = tail as NSString
            let regex = try! NSRegularExpression(pattern: #"(\d+) bytes"#)
            let value = regex.matches(in: tail, range: NSRange(location: 0, length: ns.length)).last.flatMap { Double(ns.substring(with: $0.range(at: 1))) }
            return min(1, (value ?? 0) / Double(max(bytes, 1)))
        }
        if text.contains(USBProgress.cancelMarker) || text.contains(USBProgress.noAccessMarker) { return USBProgress.parse(log).map { USBProgress(step: $0.step, percent: nil) } }
        if text.contains(doneMarker) { return USBProgress(step: String(localized: "Fertig – USB-Stick ist bereit"), percent: 100) }
        if let value = share(after: verifyMarker) { return USBProgress(step: String(localized: "USB-Stick wird geprüft"), percent: 60 + value * 40) }
        if let value = share(after: writeMarker) { return USBProgress(step: String(localized: "Abbild wird auf den USB-Stick geschrieben"), percent: value * 60) }
        return text.contains(USBProgress.checkMarker) ? USBProgress(step: String(localized: "Ziel-Laufwerk wird geprüft"), percent: nil) : nil
    }
}
