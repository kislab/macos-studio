import CryptoKit
import Foundation

/// "OSStudio Revive": SystemRescue on a FAT32 stick plus our rescue program and its own login for the workshop database.
/// FAT32 instead of a raw image, so files can be added. Starts on Intel Macs and PCs with UEFI.
public enum RescueStick {
    /// Smallest stick: SystemRescue plus room for the additions.
    public static let minimumBytes: Int64 = 3_500_000_000
    public static let folder = "osstudio"
    public static let programFiles = ["rettung.py", "rettung_core.py", "start.sh", "logo.png", "start.png", "osstudio.img"]
    public static let autorun = "autorun"
    /// Virus scanner and virus list, loaded by native/fetch-scanner.sh when OS Studio is built.
    public static let scanner = "scanner"
    public static let configFile = "osstudio.yaml"
    public static let bootMenu = "boot/grub/grubsrcd.cfg"
    public static let system = "sysresccd/x86_64/airootfs.sfs"
    public static let systemChecksum = "sysresccd/x86_64/airootfs.sha512"

    /// Volume name SystemRescue looks for when it starts ("RESCUE1304"), from its boot menu.
    public static func volumeLabel(bootMenu: String) -> String? {
        guard let range = bootMenu.range(of: #"archisolabel=[A-Z0-9_]{1,11}(?=["\s])"#, options: .regularExpression) else { return nil }
        return String(bootMenu[range].dropFirst("archisolabel=".count))
    }
    /// The menu stays hidden and the first entry starts at once with OS Studio's own start animation (osstudio.img). Holding Esc or Shift shows the menu.
    public static func adaptedMenu(_ text: String) -> String {
        // The OSStudio Revive image already carries the adapted menu; never process it twice.
        if text.contains("menuentry 'OSStudio Revive'") { return text }
        var text = text.replacingOccurrences(of: "set timeout=30", with: "set timeout_style=hidden\n\tset timeout=1")
            .replacingOccurrences(of: "set color_normal=black/cyan", with: "set color_normal=black/black")
            .replacingOccurrences(of: "echo \"Switching to gfxterm\"", with: "insmod png\n\t\tinsmod gfxterm_background")
            .replacingOccurrences(of: "\t\tterminal_output gfxterm\n", with: "\t\tterminal_output gfxterm\n\t\tset color_normal=dark-gray/black\n\t\tbackground_image /osstudio/start.png\n\t\techo\n")
            .replacingOccurrences(of: "set menu_color_normal=black/cyan", with: "set menu_color_normal=light-gray/black")
            .replacingOccurrences(of: "set menu_color_highlight=black/light-gray", with: "set menu_color_highlight=white/blue")
            .replacingOccurrences(of: "set gfxmode=640x480", with: "set gfxmode=auto")
        let name = "'Boot SystemRescue using default options'"
        guard let start = text.range(of: name), let end = text.range(of: "\n}", range: start.upperBound ..< text.endIndex) else { return text }
        let entry = String(text[start.lowerBound ..< end.lowerBound])
        let quiet = entry.replacingOccurrences(of: name, with: "'OSStudio Revive'")
            .replacingOccurrences(of: "iomem=relaxed", with: "iomem=relaxed rdinit=/osstudio-revive quiet loglevel=0 vt.global_cursor_default=0 systemd.show_status=false rd.udev.log_level=0")
            .replacingOccurrences(of: "x86_64/sysresccd.img", with: "x86_64/sysresccd.img /osstudio/osstudio.img")
        // The original entry stays in the hidden menu, for machines on which something hangs.
        text.replaceSubrange(start.lowerBound ..< end.lowerBound, with: quiet + "\n}\n\nmenuentry 'OSStudio Revive (Startmeldungen anzeigen)'" + entry.dropFirst(name.count))
        return text
    }
    /// SHA-512 from the "<hash>  airootfs.sfs" file next to the system image.
    public static func checksum(_ text: String) -> String? {
        let hash = text.split(whereSeparator: { $0.isWhitespace }).first.map { $0.lowercased() } ?? ""
        return hash.count == 128 && hash.allSatisfy(\.isHexDigit) ? hash : nil
    }
    public static func sha512(of file: URL, progress: (Double) -> Void = { _ in }) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)      // read the stick, not the Mac's memory
        let total = Double(try handle.seekToEnd()); try handle.seek(toOffset: 0)
        var hasher = SHA512(), done = 0.0
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 8 << 20), !data.isEmpty else { return false }
            hasher.update(data: data); done += Double(data.count); progress(done / max(total, 1)); return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The stick's own login. The password exists only on the stick; the server keeps a hash.
    public struct Access: Equatable, Sendable {
        public let username: String, password: String
        public static func random() -> Access {
            func hex(_ count: Int) -> String { (0..<count).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined() }
            return Access(username: "stick-" + hex(6), password: hex(24))
        }
        public func file(server: URL, location: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["server": server.absoluteString, "username": username, "password": password, "location": location], options: [.sortedKeys])
        }
        public func fields(location: String, label: String) -> [String: Any] {
            ["username": username, "password": password, "passwordConfirm": password, "location": location, "label": String(label.prefix(80))]
        }
    }
    /// Wi-Fi the stick joins by itself, for computers without a working screen or keyboard. Stored on the stick in plain text.
    public struct Wifi: Equatable, Sendable {
        public let name: String, password: String
        /// nil without a name; WPA passwords have 8 to 63 characters, an open network has none.
        public init?(name: String, password: String) {
            guard !name.isEmpty, name.utf8.count <= 32, password.isEmpty || (8...63).contains(password.count) else { return nil }
            self.name = name; self.password = password
        }
    }
    /// Copies our program, configuration and login next to SystemRescue and removes the "._" files macOS leaves on FAT
    /// (SystemRescue would read them as broken configuration).
    public static func addProgram(to volume: URL, from resources: URL, access: Data, wifi: Wifi? = nil) throws {
        let fm = FileManager.default
        let own = volume.appendingPathComponent(folder)
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        for name in programFiles { try Data(contentsOf: resources.appendingPathComponent(name)).write(to: own.appendingPathComponent(name)) }
        let supply = resources.appendingPathComponent(scanner)
        for part in ["pakete", "liste"] {
            let from = supply.appendingPathComponent(part), to = own.appendingPathComponent(scanner).appendingPathComponent(part)
            guard let names = try? fm.contentsOfDirectory(atPath: from.path).filter({ !$0.hasPrefix(".") }) else { continue }
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            for name in names { try autoreleasepool { try Data(contentsOf: from.appendingPathComponent(name), options: .mappedIfSafe).write(to: to.appendingPathComponent(name)) } }
        }
        try access.write(to: own.appendingPathComponent("zugang.json"))
        if let wifi { try JSONSerialization.data(withJSONObject: ["name": wifi.name, "password": wifi.password], options: [.sortedKeys]).write(to: own.appendingPathComponent("wlan.json")) }
        try Data(contentsOf: resources.appendingPathComponent(configFile)).write(to: volume.appendingPathComponent("sysrescue.d/500-osstudio.yaml"))
        try fm.createDirectory(at: volume.appendingPathComponent("autorun"), withIntermediateDirectories: true)
        try Data(contentsOf: resources.appendingPathComponent(autorun)).write(to: volume.appendingPathComponent("autorun/autorun"))
        let menu = volume.appendingPathComponent(bootMenu)
        try Data(adaptedMenu(try String(contentsOf: menu, encoding: .utf8)).utf8).write(to: menu)
        // Foundation's directory listing hides "._" files, so find(1) removes them.
        let find = Process()
        find.executableURL = URL(fileURLWithPath: "/usr/bin/find")
        find.arguments = [volume.path, "-xdev", "-type", "f", "-name", "._*", "-delete"]
        find.standardError = FileHandle.nullDevice      // folders macOS keeps to itself (.Trashes)
        try find.run(); find.waitUntilExit()
    }
}

public extension Workshop {
    /// Report of one rescue, written by a rescue stick.
    struct Rescue: Codable, Identifiable, Equatable, Sendable {
        /// Location it belongs to; empty until one takes it, then all locations see it.
        public var location = ""
        public var isFree: Bool { location.isEmpty }
        public var id = "", key = "", title = "", machine = "", disk = "", serial = "", health = "", healthDetail = ""
        public var mode = "", state = "", target = "", folder = "", message = ""
        public var diskBytes = 0.0, rescuedBytes = 0.0, badBytes = 0.0, progress = 0.0
        public var created: Date?, updated: Date?
        enum CodingKeys: String, CodingKey {
            case location, id, key, title, machine, disk, serial = "disk_serial", health, healthDetail = "health_detail", mode, state, target, folder, message
            case diskBytes = "disk_bytes", rescuedBytes = "rescued_bytes", badBytes = "bad_bytes", progress, created, updated
        }
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
            func number(_ key: CodingKeys) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil) ?? 0 }
            id = try c.decode(String.self, forKey: .id)
            location = text(.location); key = text(.key); title = text(.title); machine = text(.machine); disk = text(.disk); serial = text(.serial); health = text(.health); healthDetail = text(.healthDetail)
            mode = text(.mode); state = text(.state); target = text(.target); folder = text(.folder); message = text(.message)
            diskBytes = number(.diskBytes); rescuedBytes = number(.rescuedBytes); badBytes = number(.badBytes); progress = min(1, max(0, number(.progress)))
            created = Workshop.date(text(.created)); updated = Workshop.date(text(.updated))
        }
        /// Finished, but something could not be read or copied (file mode only says so in its message).
        public var hasGaps: Bool { badBytes > 0 || message.hasPrefix("Dateien kopiert, aber") }
        /// Running, but the stick has not reported for a while: switched off, or no internet.
        public func isSilent(now: Date = Date()) -> Bool { state == "running" && now.timeIntervalSince(updated ?? now) > 300 }
        /// Customer data that has been lying around for `days` days and still exists.
        public func isOutdated(days: Int, now: Date = Date()) -> Bool {
            guard days > 0, rescuedBytes > 0, state != "running" || isSilent(now: now), let date = updated ?? created else { return false }
            return now.timeIntervalSince(date) >= Double(days) * 86_400
        }
        /// Finished, but the saved data is gone; only the report is left.
        public var isErased: Bool { state == "done" && rescuedBytes == 0 }
        /// Not finished: running, paused or failed.
        public var isOpen: Bool { state != "done" }
        /// Share of the disk that was saved, for whole disks only. Rounded down, so a gap never reads "100 %".
        public var savedPercent: Double? {
            guard mode == "image", diskBytes > 0, rescuedBytes > 0 else { return nil }
            let percent = min(100, rescuedBytes / diskBytes * 100)
            return badBytes > 0 ? min(99.99, (percent * 100).rounded(.down) / 100) : percent
        }
        public func matches(_ query: String) -> Bool {
            query.isEmpty || [title, machine, disk, serial, target, message].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        /// The rescued folder on a mounted drive; only a plain path below the drive is accepted.
        public func location(volumes: [URL]) -> URL? {
            let parts = folder.split(separator: "/").map(String.init)
            guard parts.count == 2, !parts.contains(".."), !parts.contains(".") else { return nil }
            return volumes.map { $0.appendingPathComponent(folder) }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
        /// Deletes the rescued data for good. Only a folder that carries the report of exactly this rescue is touched.
        public func deleteData(at url: URL) throws {
            let parts = url.standardizedFileURL.pathComponents
            let report = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("bericht.json")))) as? [String: Any]
            let link = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true
            guard parts.count >= 2, parts[parts.count - 2] == "OS-Studio-Rettung", !link, !key.isEmpty, report?["key"] as? String == key else { throw CocoaError(.fileNoSuchFile) }
            // The report goes last: after an interruption the rest can still be found and deleted.
            let fm = FileManager.default
            for name in try fm.contentsOfDirectory(atPath: url.path) where name != "bericht.json" && !name.hasPrefix("._") { try fm.removeItem(at: url.appendingPathComponent(name)) }
            try fm.removeItem(at: url)
        }
    }
    /// Report of one of the stick's other tools. `facts` and `results` come ready to read from the stick.
    struct Check: Decodable, Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable, CaseIterable { case test, profile, clone, erase, virus, windows, stress, restore, intake, backup, password }
        public struct Fact: Equatable, Sendable { public var name, value: String }
        /// level: good, warning, bad or unknown
        public struct Result: Equatable, Sendable { public var name, level, detail: String }
        public var id = "", location = "", title = "", machine = "", serial = "", state = "", message = "", progress = 0.0
        public var kind = Kind.test
        public var facts: [Fact] = [], results: [Result] = []
        public var created: Date?, updated: Date?
        public var isFree: Bool { location.isEmpty }
        private struct Content: Decodable { var facts: [[String]]?, results: [[String]]? }
        enum CodingKeys: String, CodingKey { case id, location, kind, title, machine, serial, state, message, progress, data, created, updated }
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
            id = try c.decode(String.self, forKey: .id)
            guard let kind = Kind(rawValue: text(.kind)) else { throw Workshop.Failure.invalidResponse }
            self.kind = kind; location = text(.location); title = text(.title); machine = text(.machine); serial = text(.serial); state = text(.state); message = text(.message)
            progress = min(1, max(0, ((try? c.decodeIfPresent(Double.self, forKey: .progress)) ?? nil) ?? 0))
            if let content = try? c.decode(Content.self, forKey: .data) {
                facts = (content.facts ?? []).compactMap { $0.count == 2 ? Fact(name: $0[0], value: $0[1]) : nil }
                results = (content.results ?? []).compactMap { $0.count == 3 ? Result(name: $0[0], level: $0[1], detail: $0[2]) : nil }
            }
            created = Workshop.date(text(.created)); updated = Workshop.date(text(.updated))
        }
        /// Running, but the stick has not reported for a while: switched off, or no internet.
        public func isSilent(now: Date = Date()) -> Bool { state == "running" && now.timeIntervalSince(updated ?? now) > 300 }
        /// Worst result; an unfinished or failed tool is never "good".
        public var level: String {
            if state == "failed" { return "bad" }
            if state != "done" { return "warning" }
            return ["bad", "warning"].first { l in results.contains { $0.level == l } } ?? "good"
        }
        /// Only a finished, checked erasure is a proof.
        public var provesErasure: Bool { kind == .erase && state == "done" && !results.isEmpty && !results.contains { $0.level == "bad" } }
        public func matches(_ query: String) -> Bool {
            query.isEmpty || ([title, machine, serial, message] + facts.map(\.value)).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
    /// Login of one rescue stick; deleting it locks the stick out.
    struct StickAccess: Codable, Identifiable, Equatable, Sendable {
        public var id = "", label = "", username = ""
        public var created: Date?
        enum CodingKeys: String, CodingKey { case id, label, username, created }
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = ((try? c.decodeIfPresent(String.self, forKey: .label)) ?? nil) ?? ""
            username = ((try? c.decodeIfPresent(String.self, forKey: .username)) ?? nil) ?? ""
            created = Workshop.date(((try? c.decodeIfPresent(String.self, forKey: .created)) ?? nil) ?? "")
        }
    }
    /// A computer started from a rescue stick, as it describes itself every few seconds.
    struct RescueMachine: Codable, Identifiable, Equatable, Sendable {
        public struct Disk: Codable, Identifiable, Equatable, Hashable, Sendable {
            public var path, name, serial: String, bytes: Int64, usb: Bool, kind, formats: String, files: Bool, health, detail: String
            /// Encrypted, and nobody has entered the password yet.
            public var locked: Bool?
            public var id: String { path + serial }
        }
        public struct Target: Codable, Identifiable, Equatable, Hashable, Sendable {
            public var path, disk, serial, name: String, bytes: Int64
            public var id: String { path + serial }
        }
        public struct Job: Codable, Equatable, Sendable {
            public var key, title, state, mode, step: String, way, ways: Int, progress, rescued, bad, speed: Double
            public var running: Bool { state == "running" }
        }
        /// Another tool of the stick at work.
        public struct Task: Codable, Equatable, Sendable { public var name, title, step: String, progress: Double }
        struct Content: Codable, Equatable, Sendable { var disks: [Disk], targets: [Target], job: Job?, task: Task?, facts: [[String]]?, stick: String?, home: String?, key: String? }
        public var id = "", stick = "", session = "", machine = ""
        /// Location that took it; empty after every start, then all locations see it.
        public var location = ""
        public var isFree: Bool { location.isEmpty }
        /// Name of the stick and the location that made it.
        public var stickName = "", home = ""
        /// Public key of this start; passwords are encrypted for it.
        public var key = ""
        public var disks: [Disk] = [], targets: [Target] = [], job: Job?
        public var task: Task?
        /// Device profile, only visible for the location that took the computer.
        public var facts: [[String]] = []
        public var isBusy: Bool { job?.running == true || task != nil }
        public var updated: Date?
        enum CodingKeys: String, CodingKey { case id, stick, session, machine, location, data, updated }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); stick = try c.decode(String.self, forKey: .stick); session = try c.decode(String.self, forKey: .session)
            machine = (try? c.decode(String.self, forKey: .machine)) ?? ""
            location = (try? c.decode(String.self, forKey: .location)) ?? ""
            updated = Workshop.date((try? c.decode(String.self, forKey: .updated)) ?? "")
            if let content = try? c.decode(Content.self, forKey: .data) { stickName = content.stick ?? ""; home = content.home ?? ""; key = content.key ?? ""; disks = content.disks; targets = content.targets; job = content.job; task = content.task; facts = (content.facts ?? []).filter { $0.count == 2 } }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id); try c.encode(stick, forKey: .stick); try c.encode(session, forKey: .session); try c.encode(machine, forKey: .machine); try c.encode(location, forKey: .location)
            try c.encode(Content(disks: disks, targets: targets, job: job, task: task, facts: facts, stick: stickName, home: home, key: key), forKey: .data)
        }
        /// It reports at least every 15 seconds.
        public func isOnline(now: Date = Date()) -> Bool { updated.map { now.timeIntervalSince($0) < 75 } ?? false }
        /// Never the disk that is being rescued itself.
        public func targets(for disk: Disk) -> [Target] { targets.filter { $0.disk != disk.path } }
        /// Content of a start order; the stick checks that both disks are still the same ones.
        public static func order(source: Disk, target: Target, mode: String, title: String, resume: Bool, groups: [String] = []) -> [String: Any] {
            ["source": identity(source), "groups": groups, "target": ["path": target.path, "serial": target.serial, "bytes": target.bytes],
             "mode": mode, "title": title, "resume": resume]
        }
        private static func identity(_ disk: Disk) -> [String: Any] { ["path": disk.path, "serial": disk.serial, "bytes": disk.bytes] }
        /// Content of an unlock order. The password is encrypted for the rescue computer; the server only passes it on.
        public func unlockOrder(_ disk: Disk, password: String) throws -> [String: Any] {
            guard let raw = Data(base64Encoded: key), let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else { throw Workshop.Failure.invalidResponse }
            let mine = Curve25519.KeyAgreement.PrivateKey()
            let secret = try mine.sharedSecretFromKeyAgreement(with: theirs)
                .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("osstudio-unlock \(session)".utf8), outputByteCount: 32)
            return ["source": Self.identity(disk), "key": mine.publicKey.rawRepresentation.base64EncodedString(), "box": try ChaChaPoly.seal(Data(password.utf8), using: secret).combined.base64EncodedString()]
        }
    }
    struct RescueCommand: Decodable, Sendable { public var id: String, state: String, answer: String }
}
