import CryptoKit
import Foundation
import StudioCore

func XCTAssertTrue(_ value: Bool, line: UInt = #line) { precondition(value, "line \(line)") }
func XCTAssertFalse(_ value: Bool, line: UInt = #line) { precondition(!value, "line \(line)") }
func XCTAssertNil<T>(_ value: T?, line: UInt = #line) { precondition(value == nil, "line \(line) \(String(describing: value))") }
func XCTAssertNotNil<T>(_ value: T?) { precondition(value != nil) }
func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T) { precondition(a == b, "Expected \(b), got \(a)") }
func XCTAssertThrows(_ body: () throws -> Void) { do { try body(); preconditionFailure("Expected an error") } catch {} }
enum SHA256Hex { static func digest(_ data: Data) -> [UInt8] { Array(CryptoKit.SHA256.hash(data: data)) } }
func XCTUnwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw NSError(domain: "Check", code: 1) }
    return value
}

extension DeviceModeMatch.USBEntry {
    var withoutLocation: Self { .init(mode: mode, ecid: ecid, locationID: nil) }
}

final class CoreTests {
    func testIPSWFlash() throws {
        let restore: [String: Any] = ["ProductVersion": "18.1", "ProductBuildVersion": "22B83",
                                      "SupportedProductTypes": ["iPhone17,1", "iPhone17,2", "Watch7,1"]]
        let data = try PropertyListSerialization.data(fromPropertyList: restore, format: .binary, options: 0)
        let info = try XCTUnwrap(IPSWInfo.parse(data))
        XCTAssertEqual(info.productTypes, ["iPhone17,1", "iPhone17,2"])
        XCTAssertTrue(info.supports("iPhone17,2")); XCTAssertFalse(info.supports("iPhone16,1"))
        XCTAssertEqual(info.platform, "iOS")
        XCTAssertEqual(IPSWInfo(version: "17.0", build: "x", productTypes: ["iPad14,1"]).platform, "iPadOS")
        let mac = try PropertyListSerialization.data(fromPropertyList: ["ProductVersion": "15.0", "SupportedProductTypes": ["Mac14,2"]], format: .xml, options: 0)
        XCTAssertNil(IPSWInfo.parse(mac))
        XCTAssertNil(IPSWInfo.parse(Data("kein plist".utf8)))

        XCTAssertTrue(CfgUtil.validECID("0x1A2B3C4D5E6F")); XCTAssertTrue(CfgUtil.validECID("123456"))
        XCTAssertFalse(CfgUtil.validECID("0x1; rm -rf /")); XCTAssertFalse(CfgUtil.validECID(""))
        let file = URL(fileURLWithPath: "/tmp/a b/iPhone.ipsw")
        XCTAssertEqual(CfgUtil.restoreArguments(ecid: "0xABC", ipsw: file) ?? [], ["-e", "0xABC", "--timeout", "180", "--progress", "restore", "-I", "/tmp/a b/iPhone.ipsw"])
        XCTAssertNil(CfgUtil.restoreArguments(ecid: "bad", ipsw: file))
        XCTAssertEqual(CfgUtil.repairArguments(ecid: "0xABC", .revive) ?? [], ["-e", "0xABC", "--timeout", "180", "--progress", "revive"])
        XCTAssertEqual(CfgUtil.repairArguments(ecid: "0xABC", .restoreLatest) ?? [], ["-e", "0xABC", "--timeout", "180", "--progress", "restore"])
        XCTAssertTrue(CfgUtil.isRetryable("Error: lost (AMRestoreErrorDomain 4013)"))
        XCTAssertTrue(CfgUtil.isRetryable("Operation \"restore\" failed on 1 devices."))
        XCTAssertFalse(CfgUtil.isRetryable("restore failed: error 3194"))
        XCTAssertNil(CfgUtil.repairArguments(ecid: "0x1; reboot", .revive))
        // "Reparieren" must keep the data: never a deleting cfgutil command and never an IPSW restore.
        let revive = CfgUtil.repairArguments(ecid: "0xABC", .revive) ?? []
        XCTAssertTrue(revive.contains("revive"))
        XCTAssertTrue(Set(revive).isDisjoint(with: ["restore", "update", "erase", "erase-content", "prepare", "-I", "--ipsw"]))
        XCTAssertTrue(CfgUtil.sameECID(cfgutil: "0x1A2B3C4D5E6F70", usbHex: "001A2B3C4D5E6F70"))
        XCTAssertTrue(CfgUtil.sameECID(cfgutil: "4096", usbHex: "1000"))
        // Real iPad Air (M1) in DFU: cfgutil list vs. iBoot USB serial
        let dfuList = #"{"Command":"list","Output":{"0x1511103C0B401E":{"locationID":1179648,"UDID":null,"ECID":"0x1511103C0B401E","name":null,"deviceType":"iPad13,17"}},"Type":"CommandOutput","Devices":["0x1511103C0B401E"]}"#
        let dfu = CfgUtil.devices(fromList: Data(dfuList.utf8))
        XCTAssertEqual(dfu.first?.productType, "iPad13,17"); XCTAssertNil(dfu.first?.udid)
        XCTAssertEqual(dfu.first?.locationID, 0x00120000)                    // ioreg "iPad@00120000"
        // Failure reports
        XCTAssertEqual(CfgUtil.errorCodes(in: "Error: The device could not be restored (AMRestoreErrorDomain 4013)"), [4013])
        XCTAssertTrue(CfgUtil.errorCodes(in: "restore failed: error 3194").contains(3194))
        let report = CfgUtil.failureReport("Step 5 of 7: Restoring\n 49%\n\"restore\" failed on iPad.\nError: lost (AMRestoreErrorDomain 4013)\nOperation \"restore\" failed on 1 devices.\n", viaHub: true)
        XCTAssertTrue(report.contains("Fehler 4013")); XCTAssertTrue(report.contains("USB-Hub")); XCTAssertTrue(report.contains("failed on iPad"))
        XCTAssertFalse(report.contains("49%"))
        XCTAssertNil(CfgUtil.explain(12345))
        let usbSerial = "SDOM:01 CPID:8103 CPRV:11 CPFM:03 SCEP:01 BDID:12 ECID:001511103C0B401E IBFL:3C SRTG:[iBoot-5540.0.0.400.2]"
        XCTAssertTrue(CfgUtil.sameECID(cfgutil: dfu.first?.ecid ?? "", usbHex: DFUGuide.field("ECID", in: usbSerial) ?? ""))
        XCTAssertTrue(DFUGuide.usbMode(productID: 4647) == .dfu)
        XCTAssertEqual(DFUGuide.ecid(fromUDIDSerial: "00008103-001511103C0B401E"), "001511103C0B401E")   // restore OS / normal
        XCTAssertNil(DFUGuide.ecid(fromUDIDSerial: "0123456789abcdef0123456789abcdef01234567"))         // old 40-hex UDID
        XCTAssertTrue(CfgUtil.sameECID(cfgutil: "0x1511103C0B401E", usbHex: DFUGuide.ecid(fromUDIDSerial: "00008103-001511103C0B401E") ?? ""))
        XCTAssertFalse(CfgUtil.sameECID(cfgutil: "0x1A2B", usbHex: "1A2C"))
        XCTAssertFalse(CfgUtil.sameECID(cfgutil: "bad", usbHex: "1A2B"))
        XCTAssertNil(CfgUtil.restoreArguments(ecid: "0xABC", ipsw: URL(fileURLWithPath: "/tmp/x.dmg")))

        let list = #"{"Command":"list","Output":{"0x1A":{"ECID":"0x1A","deviceType":"iPhone15,2","name":"Kevins iPhone","UDID":"abc"},"0x2B":{"ECID":"0x2B","deviceType":"iPad8,1","name":""},"bad":{"ECID":"x y"}},"Type":"CommandOutput","Devices":["0x1A","0x2B"]}"#
        let devices = CfgUtil.devices(fromList: Data(list.utf8))
        XCTAssertEqual(devices.map(\.ecid), ["0x2B", "0x1A"])
        XCTAssertEqual(devices[1].modelName, "iPhone 14 Pro"); XCTAssertEqual(devices[1].udid, "abc")
        XCTAssertTrue(CfgUtil.devices(fromList: Data(#"{"Command":"list","Output":{},"Devices":[]}"#.utf8)).isEmpty)
        XCTAssertTrue(CfgUtil.devices(fromList: Data("Fehler".utf8)).isEmpty)

        XCTAssertEqual(CfgUtil.percent(in: "Restoring 12%\nRestoring 47.5 %"), 47.5)
        XCTAssertNil(CfgUtil.percent(in: "Waiting for device")); XCTAssertNil(CfgUtil.percent(in: "250%"))
        // Step-wise cfgutil output → steady overall progress
        var steps = CfgUtil.StepProgress()
        XCTAssertNil(steps.overall)
        steps.consume("Step 1 of 4: Preparing\n 50%\n")
        XCTAssertEqual(steps.overall, 12.5); XCTAssertEqual(steps.title, "Preparing")
        steps.consume("Step 2 of 4: Restoring iPad\n 49")         // line split across chunks
        steps.consume("%\n")
        XCTAssertEqual(steps.step, 2); XCTAssertEqual(steps.stepPercent, 49)
        XCTAssertTrue(abs((steps.overall ?? 0) - 37.25) < 0.01)
        steps.consume("Schritt 4 von 4: Abschließen 100%\n")
        XCTAssertEqual(steps.overall, 100); XCTAssertEqual(steps.title, "Abschließen")
        steps.consume("Step 3 of 4: x\n 0%\n")                   // never goes backwards
        XCTAssertEqual(steps.overall, 100)
        XCTAssertEqual(CfgUtil.lastLine(in: "a\r\nVerifying restore\n\n"), "Verifying restore")
        XCTAssertTrue(CfgUtil.locate { $0.hasPrefix("/usr/local") } == "/usr/local/bin/cfgutil")
        XCTAssertNil(CfgUtil.locate { _ in false })
    }
    func testFileVerify() {
        XCTAssertTrue(FileVerify.result(actualSize: 100, expectedSize: 100, actualSHA1: "ab", expectedSHA1: "AB") == .ok)
        XCTAssertTrue(FileVerify.result(actualSize: 90, expectedSize: 100, actualSHA1: nil, expectedSHA1: nil) == .wrongSize(expected: 100, actual: 90))
        XCTAssertTrue(FileVerify.result(actualSize: 100, expectedSize: 100, actualSHA1: "cd", expectedSHA1: "ab") == .wrongChecksum)
        XCTAssertTrue(FileVerify.result(actualSize: nil, expectedSize: 100, actualSHA1: nil, expectedSHA1: nil) == .missing)
        XCTAssertTrue(FileVerify.result(actualSize: 100, expectedSize: 100, actualSHA1: nil, expectedSHA1: "ab") == .noReference)
        XCTAssertTrue(FileVerify.result(actualSize: 100, expectedSize: nil, actualSHA1: nil, expectedSHA1: nil) == .noReference)
        XCTAssertTrue(Disk.hasSpace(forPath: NSTemporaryDirectory(), need: 0))
        XCTAssertFalse(Disk.hasSpace(forPath: NSTemporaryDirectory(), need: Int64.max - 1))
        // Space macOS frees on demand counts, as in Finder; volumes without that value report 0.
        XCTAssertEqual(Disk.usable(immediate: 30_000_000_000, important: 60_000_000_000), 60_000_000_000)
        XCTAssertEqual(Disk.usable(immediate: 30_000_000_000, important: 0), 30_000_000_000)
        XCTAssertEqual(Disk.usable(immediate: 30_000_000_000, important: nil), 30_000_000_000)
        XCTAssertNil(Disk.usable(immediate: nil, important: 0))
        XCTAssertEqual(Disk.installerNeed(bytes: 18e9), 41_000_000_000)
        XCTAssertEqual(Disk.installerNeed(bytes: 18e9, alreadyLoaded: 18_000_000_000), 23_000_000_000)
        XCTAssertEqual(Disk.installerNeed(bytes: 0), 20_000_000_000)
    }
    func testSystemRescue() throws {
        let html = #"<a href="https://fastly-cdn.system-rescue.org/releases/9.06/systemrescue-9.06-amd64.iso"> <a href="https://fastly-cdn.system-rescue.org/releases/13.04/systemrescue-13.04-amd64.iso"> <a href="/releases/14.00/systemrescue-14.00-amd64.iso.sha256">"#
        XCTAssertEqual(SystemRescue.newestVersion(html: html), "13.04")
        XCTAssertNil(SystemRescue.newestVersion(html: "<html></html>"))
        let hash = String(repeating: "ab", count: 32)
        XCTAssertEqual(SystemRescue.checksum(text: hash + " *a.iso\n", fileName: "a.iso"), hash)
        XCTAssertNil(SystemRescue.checksum(text: hash + " *b.iso", fileName: "a.iso"))
        XCTAssertNil(SystemRescue.checksum(text: "1234 *a.iso", fileName: "a.iso"))
        XCTAssertEqual(SystemRescue.fallback.url.absoluteString, "https://github.com/kislab/macos-studio/releases/download/v1.31.0/osstudio-revive-1.31.0-amd64.iso")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try SystemRescue.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testImageWriter() async throws {
        let list: [String: Any] = ["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk4", "Partitions": [["DeviceIdentifier": "disk4s1", "VolumeName": "EFI", "VolumeUUID": "E"], ["DeviceIdentifier": "disk4s2"], ["DeviceIdentifier": "disk4s3", "VolumeName": "DATEN", "VolumeUUID": "U1", "MountPoint": "/Volumes/DATEN"]]],
            ["DeviceIdentifier": "disk5", "APFSPhysicalStores": [["DeviceIdentifier": "disk4s2"]], "APFSVolumes": [["DeviceIdentifier": "disk5s1", "VolumeName": "Backup", "VolumeUUID": "U2", "MountPoint": "/Volumes/Backup"]]]]]
        let volumes = try XCTUnwrap(ImageTarget.volumes(list: list)["disk4"])
        XCTAssertEqual(volumes.map(\.name).sorted(), ["Backup", "DATEN"])
        let info: [String: Any] = ["Internal": false, "WholeDisk": true, "BusProtocol": "USB", "VirtualOrPhysical": "Physical", "WritableMedia": true,
                                   "DeviceIdentifier": "disk4", "Size": NSNumber(value: 8_000_000_000), "MediaName": "It's", "DeviceTreePath": "P"]
        let target = try XCTUnwrap(ImageTarget.validated(info, volumes: volumes))
        XCTAssertTrue(target.safetyCheck.contains("'U1'") && target.safetyCheck.contains("'U2'") && target.safetyCheck.contains("'It'\\''s'"))
        for (key, value) in [("Internal", true), ("WholeDisk", false), ("BusProtocol", "SATA"), ("VirtualOrPhysical", "Virtual"), ("WritableMedia", false), ("DeviceIdentifier", "disk4s1")] as [(String, Any)] {
            var wrong = info; wrong[key] = value
            XCTAssertNil(ImageTarget.validated(wrong, volumes: []))
        }
        XCTAssertNil(ImageTarget.validated(info, volumes: [.init(identifier: "disk5s5", name: "Data", mount: "/System/Volumes/Data", uuid: "U")]))
        XCTAssertNil(ImageWriter.parse("Password:", bytes: 100))
        let start = USBProgress.checkMarker + "\r\n" + ImageWriter.writeMarker + "\r\n"
        XCTAssertEqual(ImageWriter.parse(start + "  50 bytes (50 B) transferred 1.0s, 5 MB/s\r", bytes: 100)?.percent, 30)
        XCTAssertEqual(ImageWriter.parse(start + "100 bytes transferred\n" + ImageWriter.verifyMarker + "\n 50 bytes (", bytes: 100)?.percent, 80)
        XCTAssertEqual(ImageWriter.parse(start + ImageWriter.doneMarker, bytes: 100)?.percent, 100)

        // The real command against a small attached disk image (no USB drive, no root needed).
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("studio-image-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true); defer { try? fm.removeItem(at: root) }
        let iso = root.appendingPathComponent("it's.iso"), dmg = root.appendingPathComponent("disk.dmg")
        try Data((0..<(5 << 20) + 2048).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }).write(to: iso)
        let hash = try SystemRescue.sha256(of: iso)
        _ = try await Command().run("/usr/bin/hdiutil", ["create", "-size", "12m", "-layout", "NONE", dmg.path], timeout: 60)
        func run(_ name: String, sha256: String, safety: String = "true", cancel: Bool = false) async throws -> CommandResult {
            let attached = try await Command().run("/usr/bin/hdiutil", ["attach", "-nomount", dmg.path], timeout: 60)
            let id = attached.output.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("/dev/disk") }.map { String($0.dropFirst(5)) } ?? ""
            XCTAssertTrue(id.range(of: #"^disk\d+$"#, options: .regularExpression) != nil)
            let job = TerminalJob(directory: root.appendingPathComponent(name))
            try fm.createDirectory(at: job.directory, withIntermediateDirectories: true)
            if cancel { job.requestCancel() }
            let drive = ImageTarget(identifier: id, media: "", bytes: 12 << 20, port: "", volumes: [])
            let command = ImageWriter.rootCommand(job: job, target: drive, image: iso.path, bytes: (5 << 20) + 2048, sha256: sha256, safety: safety)
            let result = try await Command().run("/bin/bash", ["-c", command], timeout: 60)
            if result.status != 0 { _ = try? await Command().run("/usr/bin/hdiutil", ["detach", id], timeout: 30) }
            return result
        }
        XCTAssertEqual(try await run("changed", sha256: hash, safety: "false").status, TerminalJob.targetChangedExit)
        XCTAssertEqual(try await run("cancel", sha256: hash, cancel: true).status, TerminalJob.cancelledExit)
        let good = try await run("good", sha256: hash)
        XCTAssertEqual(good.status, 0)
        XCTAssertTrue(good.output.contains(ImageWriter.doneMarker))
        XCTAssertEqual(try await run("bad", sha256: String(repeating: "0", count: 64)).status, ImageWriter.mismatchExit)
    }
    func testRescueCheck() throws {
        func check(_ text: String) throws -> Workshop.Check { try JSONDecoder().decode(Workshop.Check.self, from: Data(text.utf8)) }
        let erased = try check(#"{"id":"a","location":"","kind":"erase","title":"4711","state":"done","progress":1,"data":{"facts":[["Festplatte","WD"],["kaputt"]],"results":[["Prüfung","good","leer"],["Reserve der SSD","warning","x"]]}}"#)
        XCTAssertTrue(erased.provesErasure && erased.isFree && erased.level == "warning" && erased.facts.count == 1 && erased.matches("wd") && !erased.matches("Toshiba"))
        XCTAssertTrue(try !check(#"{"id":"a","kind":"erase","state":"stopped","data":{"results":[["Prüfung","good",""]]}}"#).provesErasure)
        XCTAssertTrue(try !check(#"{"id":"a","kind":"erase","state":"done","data":{"results":[["Prüfung","bad",""]]}}"#).provesErasure)
        XCTAssertTrue(try !check(#"{"id":"a","kind":"erase","state":"done","data":null}"#).provesErasure)
        XCTAssertNil(try? check(#"{"id":"a","kind":"neu","state":"done"}"#))
        let machine = try JSONDecoder().decode(Workshop.RescueMachine.self, from: Data(#"{"id":"m","stick":"s","session":"x","data":{"disks":[],"targets":[],"job":null,"task":{"name":"Sicher löschen","title":"4711","step":"läuft","progress":0.5},"facts":[["Modell","M"],["x"]]}}"#.utf8))
        XCTAssertTrue(machine.isBusy && machine.task?.progress == 0.5 && machine.facts.count == 1)
    }
    func testRescueStick() throws {
        let menu = "set timeout=30\n\tarchiso_param=\"archisolabel=RESCUE1304\"\nmenuentry 'Boot SystemRescue using default options' {\n\tlinux /vmlinuz iomem=relaxed\n\tinitrd /x86_64/sysresccd.img\n}\n"
        XCTAssertEqual(RescueStick.volumeLabel(bootMenu: menu), "RESCUE1304")
        XCTAssertNil(RescueStick.volumeLabel(bootMenu: "archisolabel=too long; rm"))
        XCTAssertNil(RescueStick.volumeLabel(bootMenu: "archisolabel=RESCUE123456789\""))   // FAT allows 11 characters
        let own = RescueStick.adaptedMenu(menu)
        XCTAssertTrue(own.contains("set timeout_style=hidden\n\tset timeout=1\n") && own.contains("menuentry 'OSStudio Revive' {\n\tlinux /vmlinuz iomem=relaxed rdinit=/osstudio-revive quiet"))
        XCTAssertTrue(own.contains("sysresccd.img /osstudio/osstudio.img\n}") && own.contains("anzeigen)' {\n\tlinux /vmlinuz iomem=relaxed\n\tinitrd /x86_64/sysresccd.img\n}"))   // the original start stays available
        XCTAssertEqual(RescueStick.checksum(String(repeating: "A", count: 128) + "  airootfs.sfs\n"), String(repeating: "a", count: 128))
        XCTAssertNil(RescueStick.checksum("abc  airootfs.sfs"))
        let a = RescueStick.Access.random(), b = RescueStick.Access.random()
        XCTAssertTrue(a != b && a.password.count == 48 && a.username.range(of: "^stick-[a-f0-9]{12}$", options: .regularExpression) != nil)
        XCTAssertEqual(a.fields(location: "L", label: String(repeating: "x", count: 200))["label"] as? String, String(repeating: "x", count: 80))

        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("studio-stick-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let volume = root.appendingPathComponent("v"), resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MacOSStudio/Resources/Rescue").standardizedFileURL
        for f in ["boot/grub", "sysrescue.d"] { try fm.createDirectory(at: volume.appendingPathComponent(f), withIntermediateDirectories: true) }
        try Data(menu.utf8).write(to: volume.appendingPathComponent(RescueStick.bootMenu))
        try Data("x".utf8).write(to: volume.appendingPathComponent("sysrescue.d/._100-defaults.yaml"))
        try RescueStick.addProgram(to: volume, from: resources, access: a.file(server: URL(string: "https://h")!, location: "Erlangen"), wifi: .init(name: "Laden", password: "geheim12"))
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("sysrescue.d/._100-defaults.yaml").path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("sysrescue.d/500-osstudio.yaml").path))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: volume.appendingPathComponent("osstudio/zugang.json"))) as? [String: String]
        XCTAssertEqual(saved ?? [:], ["server": "https://h", "username": a.username, "password": a.password, "location": "Erlangen"])

        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: volume.appendingPathComponent("osstudio/wlan.json"))) as? [String: String] ?? [:], ["name": "Laden", "password": "geheim12"])
        for part in ["pakete", "liste"] {      // the virus scanner, when it has been fetched
            let from = resources.appendingPathComponent("scanner/" + part)
            guard fm.fileExists(atPath: from.path) else { continue }
            for name in try fm.contentsOfDirectory(atPath: from.path) where !name.hasPrefix(".") { XCTAssertTrue(!name.contains(":") && fm.contentsEqual(atPath: from.appendingPathComponent(name).path, andPath: volume.appendingPathComponent("osstudio/scanner/\(part)/\(name)").path)) }
        }
        XCTAssertNil(RescueStick.Wifi(name: "", password: "geheim12")); XCTAssertNil(RescueStick.Wifi(name: "Laden", password: "kurz")); XCTAssertTrue(RescueStick.Wifi(name: "Offen", password: "") != nil)
        let m = try JSONDecoder().decode(Workshop.RescueMachine.self, from: Data(#"{"id":"m","stick":"s","session":"abcdefgh","machine":"Apple","updated":"2026-12-22 16:04:20.317Z","data":{"version":1,"disks":[{"path":"/dev/sda","name":"A","serial":"1","bytes":5,"usb":false,"kind":"Mac","formats":"APFS","files":true,"health":"bad","detail":"x"}],"targets":[{"path":"/dev/sda1","disk":"/dev/sda","serial":"1","name":"Z","bytes":4},{"path":"/dev/sdb1","disk":"/dev/sdb","serial":"2","name":"Z","bytes":9}],"job":null}}"#.utf8))
        XCTAssertTrue(m.isFree && m.stickName.isEmpty)
        let taken = try JSONDecoder().decode(Workshop.RescueMachine.self, from: Data(#"{"id":"m","stick":"s","session":"abcdefgh","location":"n","data":{"version":1,"disks":[],"targets":[],"job":null,"stick":"Theke","home":"Erlangen"}}"#.utf8))
        XCTAssertTrue(!taken.isFree && taken.stickName == "Theke" && taken.home == "Erlangen")
        XCTAssertEqual(m.targets(for: m.disks[0]).map(\.path), ["/dev/sdb1"])      // never onto the disk itself
        let seen = try XCTUnwrap(m.updated)
        XCTAssertTrue(m.isOnline(now: seen.addingTimeInterval(30))); XCTAssertFalse(m.isOnline(now: seen.addingTimeInterval(120)))
        XCTAssertEqual((Workshop.RescueMachine.order(source: m.disks[0], target: m.targets[1], mode: "image", title: "4711", resume: true)["source"] as? [String: Any])?["serial"] as? String, "1")

        // A password for the rescue computer: only its private key opens it, and only for this start.
        let theirs = Curve25519.KeyAgreement.PrivateKey(); var closed = m; closed.key = theirs.publicKey.rawRepresentation.base64EncodedString()
        let sealed = try closed.unlockOrder(m.disks[0], password: "geheim äöü"); XCTAssertNil(try? m.unlockOrder(m.disks[0], password: "x"))
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: XCTUnwrap(Data(base64Encoded: sealed["key"] as? String ?? "")))
        let shared = try theirs.sharedSecretFromKeyAgreement(with: sender).hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("osstudio-unlock abcdefgh".utf8), outputByteCount: 32)
        XCTAssertEqual(String(decoding: try ChaChaPoly.open(.init(combined: XCTUnwrap(Data(base64Encoded: sealed["box"] as? String ?? ""))), using: shared), as: UTF8.self), "geheim äöü")

        var old = Workshop.Rescue(); old.state = "done"; old.mode = "image"; old.rescuedBytes = 99_999_999; old.diskBytes = 100_000_000; old.badBytes = 1; old.updated = seen
        XCTAssertTrue(old.isOutdated(days: 30, now: seen.addingTimeInterval(30 * 86_400))); XCTAssertFalse(old.isOutdated(days: 30, now: seen.addingTimeInterval(29 * 86_400))); XCTAssertFalse(old.isOutdated(days: 0, now: .distantFuture))
        XCTAssertTrue(!old.isErased && !old.isOpen); XCTAssertEqual(old.savedPercent, 99.99); XCTAssertTrue(old.isFree); old.rescuedBytes = 0; XCTAssertTrue(old.isErased); XCTAssertFalse(old.isOutdated(days: 30, now: .distantFuture)); old.mode = "files"; XCTAssertNil(old.savedPercent)

        var r = try JSONDecoder().decode(Workshop.Rescue.self, from: Data(#"{"id":"1","title":"4711","state":"running","progress":0.4,"bad_bytes":512,"folder":"OS-Studio-Rettung/4711 a","updated":"2026-12-22 16:04:20.317Z"}"#.utf8))
        let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: drive) }
        func rescued(_ name: String, key: String) throws -> URL {
            let folder = drive.appendingPathComponent("OS-Studio-Rettung/" + name); try FileManager.default.createDirectory(at: folder.appendingPathComponent("dateien"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("festplatte.dmg")); try JSONSerialization.data(withJSONObject: ["key": key]).write(to: folder.appendingPathComponent("bericht.json")); return folder
        }
        let mine = try rescued("4711 a", key: "k1"), other = try rescued("4711 b", key: "k2"); r.key = "k1"
        XCTAssertNil(try? r.deleteData(at: other)); XCTAssertNil(try? r.deleteData(at: drive)); XCTAssertTrue(FileManager.default.fileExists(atPath: other.appendingPathComponent("festplatte.dmg").path))
        XCTAssertEqual(r.location(volumes: [drive])?.lastPathComponent, "4711 a"); try r.deleteData(at: mine)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mine.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertTrue(r.progress == 0.4 && r.badBytes == 512 && r.disk.isEmpty && r.matches("471") && !r.matches("zzz"))
        let date = try XCTUnwrap(r.updated)
        XCTAssertFalse(r.isSilent(now: date.addingTimeInterval(200)))
        XCTAssertTrue(r.isSilent(now: date.addingTimeInterval(400)))
        XCTAssertNil(r.location(volumes: [volume]))
        try fm.createDirectory(at: volume.appendingPathComponent(r.folder), withIntermediateDirectories: true)
        XCTAssertTrue(r.location(volumes: [volume]) != nil)
        XCTAssertTrue(r.hasGaps)
        r.badBytes = 0
        XCTAssertFalse(r.hasGaps)
        r.message = "Dateien kopiert, aber: 1 Datei ließ sich nicht kopieren"
        XCTAssertTrue(r.hasGaps)
        r.folder = "../v"
        XCTAssertNil(r.location(volumes: [volume]))
    }
    func testVDM() {
        XCTAssertEqual(VDM.fourCC("VDMs"), 0x56444D73)
        XCTAssertEqual(VDM.fourCC("DBMa"), 0x44424D61)
        XCTAssertEqual(VDM.fourCC("LOCK"), 0x4C4F434B)
        XCTAssertEqual(VDM.fourCC("Gaid"), 0x47616964)
        XCTAssertEqual(VDM.args(for: VDM.dfuWords), [0x33, 0x12, 0x80, 0xAC, 0x05, 0x06, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01, 0x80])
        XCTAssertEqual(VDM.args(for: VDM.rebootWords), [0x33, 0x12, 0x80, 0xAC, 0x05, 0x05, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80])
        XCTAssertEqual(VDM.replyHeader(for: VDM.dfuWords), 0x05AC8052)
        XCTAssertEqual(VDM.key(fromBoardName: Array("J416".utf8)), 0x4A343136)
        XCTAssertEqual(VDM.keyBytes(fromBoardName: Array("J416".utf8)), [0x36, 0x31, 0x34, 0x4A])
    }
    func testDeviceModeMatch() {
        typealias E = DeviceModeMatch.USBEntry
        let dfuPad = FlashDevice(ecid: "0x1A2B3C4D5E6F", productType: "iPad13,4", name: "", udid: nil, locationID: 0x100000)
        let recPhone = FlashDevice(ecid: "0xAABBCCDD0011", productType: "iPhone17,1", name: "", udid: nil, locationID: 0x200000)
        let dfuUSB = E(mode: .dfu, ecid: "00001A2B3C4D5E6F", locationID: 0x100000)
        let recUSB = E(mode: .recovery, ecid: "0000AABBCCDD0011", locationID: 0x200000)
        // By ECID, regardless of order or location
        XCTAssertTrue(DeviceModeMatch.usbMode(for: dfuPad, among: [recUSB, dfuUSB]) == .dfu)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: recPhone, among: [dfuUSB, recUSB]) == .recovery)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: dfuPad, among: [E(mode: .dfu, ecid: "1A2B3C4D5E6F", locationID: 0x999)]) == .dfu)
        // Decimal ECID from cfgutil
        let decimal = FlashDevice(ecid: String(UInt64(0x1A2B3C4D5E6F)), productType: "iPad13,4", name: "", udid: nil)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: decimal, among: [recUSB, dfuUSB]) == .dfu)
        // Serial unreadable: location decides
        let noSerialDFU = E(mode: .dfu, ecid: nil, locationID: 0x100000), noSerialRec = E(mode: .recovery, ecid: nil, locationID: 0x200000)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: dfuPad, among: [noSerialRec, noSerialDFU]) == .dfu)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: recPhone, among: [noSerialDFU, noSerialRec]) == .recovery)
        // A USB device with another ECID at the same location is not this device
        XCTAssertNil(DeviceModeMatch.usbMode(for: dfuPad, among: [E(mode: .recovery, ecid: "0000AABBCCDD0011", locationID: 0x100000)], others: [recPhone]))
        // Neither ECID nor location: a single DFU/recovery device on USB is this one
        let bare = FlashDevice(ecid: "0x1A2B3C4D5E6F", productType: "iPad13,4", name: "", udid: nil)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: bare, among: [E(mode: .dfu, ecid: nil, locationID: nil), E(mode: .normal, ecid: nil, locationID: nil)]) == .dfu)
        XCTAssertTrue(DeviceModeMatch.usbMode(for: bare, among: [E(mode: .recovery, ecid: nil, locationID: nil)]) == .recovery)
        // Two candidates: no guessing
        XCTAssertNil(DeviceModeMatch.usbMode(for: bare, among: [E(mode: .dfu, ecid: nil, locationID: nil), E(mode: .recovery, ecid: nil, locationID: nil)]))
        // …unless the other one is claimed by the second listed device
        XCTAssertTrue(DeviceModeMatch.usbMode(for: bare, among: [dfuUSB.withoutLocation, recUSB.withoutLocation], others: [bare, recPhone]) == .dfu)
        // Normal-mode device (has UDID) is never guessed into DFU
        let normal = FlashDevice(ecid: "0x77", productType: "iPhone17,1", name: "", udid: "00008140-000000000077")
        XCTAssertNil(DeviceModeMatch.usbMode(for: normal, among: [E(mode: .dfu, ecid: nil, locationID: nil)]))
        // USB product IDs
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x1227) == .dfu)
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x1281) == .recovery)
    }

    func testDFUGuide() {
        XCTAssertTrue(DFUGuide.method(for: "iPhone17,1") == .faceIDiPhone)
        XCTAssertTrue(DFUGuide.method(for: "iPhone10,1") == .faceIDiPhone)   // iPhone 8 uses the new sequence
        XCTAssertTrue(DFUGuide.method(for: "iPhone12,8") == .faceIDiPhone)   // SE 2
        XCTAssertTrue(DFUGuide.method(for: "iPhone9,3") == .iPhone7)
        XCTAssertTrue(DFUGuide.method(for: "iPhone8,1") == .homeButtoniPhone)
        XCTAssertTrue(DFUGuide.method(for: "iPad16,6") == .faceIDiPad)
        XCTAssertTrue(DFUGuide.method(for: "iPad12,1") == .homeButtoniPad)
        XCTAssertTrue(DFUGuide.method(for: "iPod9,1") == .homeButtoniPhone)
        XCTAssertNil(DFUGuide.method(for: "Watch1,1"))
        XCTAssertTrue(DFUGuide.Method.allCases.allSatisfy { !DFUGuide.steps(for: $0).isEmpty })
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x1227) == .dfu)
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x1281) == .recovery)
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x12a8) == .normal)          // normal iPhone
        XCTAssertTrue(DFUGuide.usbMode(productID: 0x12ab) == .normal)          // normal iPad
        XCTAssertNil(DFUGuide.usbMode(productID: 0x8600))                      // other Apple USB device
        let serial = "CPID:8030 CPRV:11 CPFM:03 SCEP:01 BDID:0C ECID:001A2B3C4D5E6F70 IBFL:3C SRTG:[iBoot-7429.61.2]"
        XCTAssertEqual(DFUGuide.field("CPID", in: serial), "8030")
        XCTAssertEqual(DFUGuide.field("ECID", in: serial), "001A2B3C4D5E6F70")
        XCTAssertEqual(DFUGuide.field("SRTG", in: serial), "iBoot-7429.61.2")
        XCTAssertNil(DFUGuide.field("SRNM", in: serial))
        XCTAssertTrue(DFUGuide.Method.allCases.allSatisfy { DFUGuide.forceRestart(for: $0).count > 20 })
        XCTAssertTrue(DFUGuide.Method.allCases.allSatisfy { DFUGuide.recoveryButtons(for: $0).contains("Laptop und Kabel") })
    }
    func testDevicePhotos() throws {
        let html = #"<h2 class="gb-header">Find the model number</h2><p>Intro</p><h2 class="gb-header">iPad&nbsp;Air 13\#u{2011}inch (M4)</h2> <img class="gb-image" alt="x" src="https://cdsassets.apple.com/live/a/ipad-air-13.png" height="1"/><h2 class="gb-header">Evil</h2> <img class="gb-image" src="https://evil.example.com/x.png"/>"#
        let photos = DevicePhotos.parse(html: html)
        XCTAssertEqual(photos.count, 1)
        XCTAssertEqual(photos["ipad air 13-inch (m4)"]?.lastPathComponent, "ipad-air-13.png")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad16,10"), "ipad air 13-inch (m4)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPhone14,6"), "iphone se (3rd generation)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad8,1"), "ipad pro 11-inch")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad6,7"), "ipad pro (12.9-inch)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad8,11"), "ipad pro 12.9-inch (4th generation)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad7,3"), "ipad pro (10.5-inch)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPad13,18"), "ipad (10th generation)")
        XCTAssertEqual(DevicePhotos.heading(for: "iPhone19,4"), "iphone duo")
        XCTAssertNil(DevicePhotos.heading(for: "iPod9,1"))
        // Free-text loaner names (typed by hand) resolve without going through DeviceNames.
        // A bare "iPhone SE" without a year or generation defaults to the 2nd generation (home-button model).
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPhone SE"), "iphone se (2nd generation)")
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPhone 13"), "iphone 13")
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPad Air (5. Generation)"), "ipad air (5th generation)")
        XCTAssertNil(DevicePhotos.heading(fromName: "iPhone-Modell iPhone SE"))
        // Year-named iPhone SE generations map to the exact generation.
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPhone SE 2020"), "iphone se (2nd generation)")
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPhone SE 2016"), "iphone se (1st generation)")
        XCTAssertEqual(DevicePhotos.heading(fromName: "iPhone SE (2022)"), "iphone se (3rd generation)")
    }
    func testFirmwareCatalog() throws {
        func restore(_ url: String, _ version: String, _ build: String, _ sha: String? = nil) -> [String: Any] {
            var r: [String: Any] = ["FirmwareURL": url, "ProductVersion": version, "BuildVersion": build]
            if let sha { r["FirmwareSHA1"] = sha }
            return ["Restore": r]
        }
        let newURL = "https://updates.cdn-apple.com/x/iPhone17,1_27.2_24B119_Restore.ipsw"
        let list: [String: Any] = ["MobileDeviceSoftwareVersionsByVersion": [
            "16": ["MobileDeviceSoftwareVersions": [
                "iPhone17,1": ["22A1": restore("https://updates.cdn-apple.com/x/old.ipsw", "18.0", "22A1")]]],
            "17": ["MobileDeviceSoftwareVersions": [
                "iPhone17,1": ["22A3351": restore(newURL, "27.2", "24B119", "9C07287009DE10D7FB47D1F60AA5D3B215CA99FC"), "22B83": ["SameAs": "22A3351"]],
                "iPhone17,2": ["Unknown": ["Universal": restore(newURL, "27.2", "24B119")]],
                "iPad8,1": ["X": restore("http://updates-http.cdn-apple.com/y/iPad_Pro_26.7_Restore.ipsw", "26.7", "23H1")],
                "AppleTV5,3": ["X": restore("https://updates.cdn-apple.com/tv.ipsw", "26.0", "T1")],
                "iPhone99,1": ["X": restore("https://evil-cdn-apple.com/a.ipsw", "27.2", "E1")]]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        let items = FirmwareCatalog.parse(data)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.devices.first, "iPhone17,1")
        let phone = try XCTUnwrap(items.first { $0.version == "27.2" })
        XCTAssertEqual(phone.devices, ["iPhone17,1", "iPhone17,2"])
        XCTAssertEqual(phone.deviceNames, ["iPhone 16 Pro", "iPhone 16 Pro Max"])
        XCTAssertEqual(phone.sha1, "9c07287009de10d7fb47d1f60aa5d3b215ca99fc")
        XCTAssertEqual(phone.platform, "iOS")
        XCTAssertTrue(phone.matches(query: "16 pro max"))
        XCTAssertFalse(phone.matches(query: "iPad"))
        let pad = try XCTUnwrap(items.first { $0.devices == ["iPad8,1"] })
        XCTAssertEqual(pad.url.absoluteString, "https://updates.cdn-apple.com/y/iPad_Pro_26.7_Restore.ipsw")
        XCTAssertEqual(pad.platform, "iPadOS")
        XCTAssertEqual(DeviceNames.name(for: "iPhone12,8"), "iPhone SE (2. Generation)")
        XCTAssertEqual(DeviceNames.name(for: "iPhone19,7"), "iPhone 18 Pro Max")
        XCTAssertEqual(DeviceNames.name(for: "iPad17,3"), "iPad Pro (13\", M5)")
        XCTAssertEqual(DeviceNames.name(for: "iPad19,2"), "iPad mini (A20 Pro)")
        XCTAssertTrue(DeviceNames.design(of: "iPad19,1") == .padFullScreen)
        XCTAssertEqual(DevicePhotos.heading(for: "iPad19,1"), "ipad mini (a20 pro)")
        XCTAssertEqual(DeviceNames.name(for: "iPhone99,9"), "iPhone-Modell iPhone99,9")
        XCTAssertTrue(DeviceNames.order("iPhone9,1", "iPhone17,1"))
        XCTAssertTrue(DeviceNames.newestFirst("iPhone13,2", "iPhone12,1"))
        XCTAssertFalse(DeviceNames.newestFirst("iPhone12,1", "iPhone13,2"))
        XCTAssertTrue(DeviceNames.newestFirst("iPhone1,1", "iPad16,6"))
        XCTAssertTrue(DeviceNames.newestFirst("iPad1,1", "iPod9,1"))
        XCTAssertTrue(DeviceNames.design(of: "iPhone10,4") == .homeButton)
        XCTAssertTrue(DeviceNames.design(of: "iPhone10,3") == .notch)
        XCTAssertTrue(DeviceNames.design(of: "iPhone14,6") == .homeButton)
        XCTAssertTrue(DeviceNames.design(of: "iPhone15,2") == .dynamicIsland)
        XCTAssertTrue(DeviceNames.design(of: "iPhone14,7") == .notch)
        XCTAssertTrue(DeviceNames.design(of: "iPhone19,2") == .dynamicIsland)
        XCTAssertTrue(DeviceNames.design(of: "iPad7,11") == .padHomeButton)
        XCTAssertTrue(DeviceNames.design(of: "iPad13,18") == .padFullScreen)
        XCTAssertTrue(DeviceNames.design(of: "iPad12,1") == .padHomeButton)
        XCTAssertTrue(DeviceNames.design(of: "iPad8,1") == .padFullScreen)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try FirmwareCatalog.sha1(of: file), "a9993e364706816aba3e25717850c26c9cd0d89d")
        var seen = 0.0
        _ = try FirmwareCatalog.sha1(of: file, progress: { seen = $0 })
        XCTAssertEqual(seen, 1)
        // Checksums cover every listed file, also older versions that parse() hides; none for the untrusted host.
        let sums = FirmwareCatalog.checksums(data)
        XCTAssertEqual(sums["iPhone17,1_27.2_24B119_Restore.ipsw"], "9c07287009de10d7fb47d1f60aa5d3b215ca99fc")
        XCTAssertNil(sums["old.ipsw"])                       // listed without SHA-1
        XCTAssertNil(sums["a.ipsw"])
    }
    func testDeviceDiscovery() throws {
        // Apple's lists: identifiers per device; newest macOS per Mac.
        func restore(_ version: String) -> [String: Any] { ["Restore": ["ProductVersion": version, "BuildVersion": "X1", "FirmwareURL": "https://updates.cdn-apple.com/x.ipsw"]] }
        let feed: [String: Any] = ["MobileDeviceSoftwareVersionsByVersion": [
            "1": ["MobileDeviceSoftwareVersions": ["Mac18,2": ["A": restore("26.4")], "VirtualMac2,1": ["A": restore("27.2")]]],
            "2": ["MobileDeviceSoftwareVersions": ["Mac18,2": ["B": restore("27.2")], "Mac14,2": ["B": restore("27.1")],
                                                   "iPad19,1": ["C": restore("27.2")], "Watch7,1": ["D": restore("13.0")], "iPhone1,1; rm": ["E": restore("1.0")]]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: feed, format: .xml, options: 0)
        XCTAssertEqual(DeviceDiscovery.macs(fromRestoreFeed: data), ["Mac18,2": "27.2", "Mac14,2": "27.1"])
        XCTAssertEqual(DeviceDiscovery.mobileIdentifiers(fromDeviceList: data), ["iPad19,1"])
        XCTAssertTrue(DeviceDiscovery.valid("MacBookPro18,3")); XCTAssertTrue(DeviceDiscovery.valid("iMac21,1"))
        XCTAssertFalse(DeviceDiscovery.valid("../x")); XCTAssertFalse(DeviceDiscovery.valid("VirtualMac2,1"))
        XCTAssertTrue(DeviceDiscovery.isMac("Macmini9,1")); XCTAssertFalse(DeviceDiscovery.isMac("iPad19,1"))
        XCTAssertEqual(DeviceDiscovery.appleDBURL(for: "iPad19,1")?.absoluteString, "https://api.appledb.dev/device/iPad19,1.json")
        XCTAssertNil(DeviceDiscovery.appleDBURL(for: "iPad19,1/../../x"))
        // AppleDB records (shape as served by api.appledb.dev)
        let pad = Data(#"{"name":"iPad mini (A20 Pro) Wi-Fi + Cellular","identifier":["iPad19,2"],"soc":"A20 Pro","type":"iPad mini","released":"2026-11-06","model":["A3596","A3597","bad"]}"#.utf8)
        let record = try XCTUnwrap(DeviceDiscovery.record(fromAppleDB: pad, identifier: "iPad19,2"))
        XCTAssertEqual(DeviceDiscovery.displayName(record), "iPad mini (A20 Pro)")
        XCTAssertEqual(record.models, ["A3596", "A3597"])
        XCTAssertNil(DeviceDiscovery.record(fromAppleDB: pad, identifier: "iPad19,1"))          // record for another device
        XCTAssertNil(DeviceDiscovery.record(fromAppleDB: Data("{}".utf8), identifier: "iPad19,2"))
        let imacData = Data(#"{"name":"iMac (24-inch, M6, 2026)","identifier":["Mac18,2"],"soc":"M6","type":"iMac","released":"2026-11-06","model":["A3589","A3590"]}"#.utf8)
        let imac = DeviceDiscovery.macModel(identifier: "Mac18,2", record: try XCTUnwrap(DeviceDiscovery.record(fromAppleDB: imacData, identifier: "Mac18,2")), newestMacOS: "27.2")
        XCTAssertEqual(imac.category, "iMac"); XCTAssertEqual(imac.year, 2026); XCTAssertEqual(imac.hw_icon, "imac_m_series.png")
        XCTAssertEqual(imac.cpu, "Apple M6"); XCTAssertEqual(imac.supported_versions, ["Golden Gate"]); XCTAssertEqual(imac.min_macos, "macOS Golden Gate 27")
        XCTAssertTrue(imac.supports(Installer(title: "macOS 27 Golden Gate", version: "27.2", build: "X")))
        XCTAssertFalse(imac.supports(Installer(title: "macOS Tahoe", version: "26.4", build: "Y")))
        XCTAssertTrue(imac.matches(query: "A3590"))
        let future = DeviceDiscovery.macModel(identifier: "Mac20,1", record: DeviceDiscovery.Record(name: "Mac Pro (2028)", type: "Mac Pro", soc: nil, released: nil, models: []), newestMacOS: "29.0")
        XCTAssertEqual(future.supported_versions, ["macOS 29"]); XCTAssertEqual(future.hw_icon, "mac_pro.png"); XCTAssertEqual(future.cpu, "Apple Silicon")
        // Learned names fill gaps; the built-in table wins.
        XCTAssertEqual(DeviceNames.name(for: "iPhone99,1"), "iPhone-Modell iPhone99,1")
        DeviceNames.learn(["iPhone99,1": "iPhone 30 Pro", "iPhone17,1": "falsch"])
        XCTAssertEqual(DeviceNames.name(for: "iPhone99,1"), "iPhone 30 Pro")
        XCTAssertEqual(DeviceNames.name(for: "iPhone17,1"), "iPhone 16 Pro")
        XCTAssertTrue(DeviceNames.isBuiltIn("iPad19,1")); XCTAssertFalse(DeviceNames.isBuiltIn("iPhone99,1"))
    }
    func testIntegrityAndLegacyInstaller() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Chunk list in Apple's CNKL layout: 36-byte header, then (UInt32 size + SHA-256) per chunk.
        func chunklist(_ pieces: [Data]) -> Data {
            func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
            var out: [UInt8] = Array("CNKL".utf8) + le(UInt32(36)) + [1, 1, 2, 0] + le(UInt64(pieces.count)) + le(UInt64(36)) + le(UInt64(36 + 36 * pieces.count))
            for piece in pieces { out += le(UInt32(piece.count)) + Array(SHA256Hex.digest(piece)) }
            return Data(out)
        }
        let a = Data(repeating: 0x41, count: 1000), b = Data("Ende".utf8)
        let file = folder.appendingPathComponent("x.dmg")
        try (a + b).write(to: file)
        let list = try XCTUnwrap(Chunklist.parse(chunklist([a, b])))
        XCTAssertEqual(list.chunks.count, 2); XCTAssertEqual(list.totalBytes, 1004)
        var last = 0.0
        XCTAssertEqual(try list.verify(file, progress: { last = $0 }), .ok)
        XCTAssertEqual(last, 1)
        try (a + Data("ENDE".utf8)).write(to: file)
        XCTAssertEqual(try list.verify(file), .mismatch(chunk: 1))
        try a.write(to: file)
        XCTAssertEqual(try list.verify(file), .wrongSize(expected: 1004, actual: 1000))
        XCTAssertNil(Chunklist.parse(Data("CNKL kaputt".utf8)))
        XCTAssertNil(Chunklist.parse(Data(repeating: 0, count: 64)))
        var truncated = chunklist([a, b]); truncated.removeLast(40)
        XCTAssertNil(Chunklist.parse(truncated))
        try (a + b).write(to: file)
        do { _ = try list.verify(file, isCancelled: { true }); XCTAssertTrue(false) } catch { XCTAssertTrue(error is CancellationError) }

        // Assembling an installer app from the 10.13–10.15 parts.
        XCTAssertEqual(LegacyInstaller.sharedSupportName(for: "InstallESDDmg.pkg"), "InstallESD.dmg")
        XCTAssertEqual(LegacyInstaller.sharedSupportName(for: "BaseSystem.chunklist"), "BaseSystem.chunklist")
        XCTAssertNil(LegacyInstaller.sharedSupportName(for: "InstallAssistantAuto.pkg"))
        let expanded = folder.appendingPathComponent("expanded")
        let app = expanded.appendingPathComponent("Payload/Install macOS Catalina.app")
        let resources = app.appendingPathComponent("Contents/Resources"), support = app.appendingPathComponent("Contents/SharedSupport")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        XCTAssertNil(LegacyInstaller.stubApp(inExpanded: expanded))                 // no createinstallmedia yet
        let tool = resources.appendingPathComponent("createinstallmedia")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(LegacyInstaller.stubApp(inExpanded: expanded)?.lastPathComponent, "Install macOS Catalina.app")
        let parts = ["InstallESDDmg.pkg", "BaseSystem.dmg", "BaseSystem.chunklist", "InstallAssistantAuto.pkg"]
        var files: [String: URL] = [:]
        for name in parts { let url = folder.appendingPathComponent(name); try Data(name.utf8).write(to: url); files[name] = url }
        // Unknown InstallInfo.plist layout → refused.
        let oldInfo: [String: Any] = ["Payload Image Info": ["URL": "InstallESDDmg.pkg", "id": "com.apple.pkg.InstallESDDmg"]]
        try PropertyListSerialization.data(fromPropertyList: oldInfo, format: .xml, options: 0).write(to: support.appendingPathComponent("InstallInfo.plist"))
        XCTAssertThrows { try LegacyInstaller.assemble(app: app, files: files) }
        let info: [String: Any] = ["Payload Image Info": ["URL": "InstallESD.dmg", "id": "com.apple.dmg.InstallESD", "version": "10.15.7"],
                                   "System Image Info": ["URL": "BaseSystem.dmg", "id": "com.apple.dmg.BaseSystem", "version": "10.15.7"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: support.appendingPathComponent("InstallInfo.plist"))
        XCTAssertThrows { try LegacyInstaller.assemble(app: app, files: ["InstallESDDmg.pkg": files["InstallESDDmg.pkg"]!]) }
        try LegacyInstaller.assemble(app: app, files: files)
        XCTAssertEqual(try String(contentsOf: support.appendingPathComponent("InstallESD.dmg"), encoding: .utf8), "InstallESDDmg.pkg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appendingPathComponent("BaseSystem.chunklist").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("InstallAssistantAuto.pkg").path))
        let local = try XCTUnwrap(LocalInstaller.inspect(app.path))
        XCTAssertNil(local.preparationIssue)
        // These apps record only the version; any build of that version matches.
        XCTAssertTrue(local.matches(Installer(title: "macOS Catalina", version: "10.15.7", build: "19H15")))
        XCTAssertFalse(local.matches(Installer(title: "macOS Catalina", version: "10.15.6", build: "19G2021")))

        // OS X 10.10 – macOS 10.12: expanded InstallOS.pkg → app in Payload, InstallESD.dmg beside it.
        let pkg = folder.appendingPathComponent("dmg-expanded/InstallOS.pkg")
        let oldApp = pkg.appendingPathComponent("Payload/Install macOS Sierra.app")
        try FileManager.default.createDirectory(at: oldApp.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        XCTAssertNil(LegacyInstaller.diskImageContents(inExpanded: folder.appendingPathComponent("dmg-expanded")))   // nothing yet
        let oldTool = oldApp.appendingPathComponent("Contents/Resources/createinstallmedia")
        try Data("#!/bin/sh\n".utf8).write(to: oldTool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldTool.path)
        XCTAssertNil(LegacyInstaller.diskImageContents(inExpanded: folder.appendingPathComponent("dmg-expanded")))   // ESD missing
        try Data("esd".utf8).write(to: pkg.appendingPathComponent("InstallESD.dmg"))
        let found = try XCTUnwrap(LegacyInstaller.diskImageContents(inExpanded: folder.appendingPathComponent("dmg-expanded")))
        XCTAssertEqual(found.app.lastPathComponent, "Install macOS Sierra.app")
        try LegacyInstaller.assemble(app: found.app, installESD: found.esd)
        XCTAssertEqual(try String(contentsOf: oldApp.appendingPathComponent("Contents/SharedSupport/InstallESD.dmg"), encoding: .utf8), "esd")
        XCTAssertNil(LocalInstaller.inspect(oldApp.path)?.preparationIssue)
        let images = AppleCatalog.diskImageInstallers
        XCTAssertEqual(images.map(\.version), ["10.12.6", "10.11.6", "10.10.5"])
        XCTAssertTrue(images.allSatisfy { $0.fromDiskImage && $0.assembledFromParts && !$0.offeredForThisMac && $0.packageURL?.host == "updates.cdn-apple.com" })
        XCTAssertFalse(Installer(title: "x", version: "15.0", build: "A", packageParts: [CatalogPart(name: "InstallAssistant.pkg", url: images[0].packageURL!, bytes: 1)]).assembledFromParts)

        // Mach-O architectures and the Rosetta hint.
        func be(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
        func le(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        let thinIntel = Data(le(0xFEEDFACF) + le(0x0100_0007) + [UInt8](repeating: 0, count: 24))
        let fat = Data(be(0xCAFEBABE) + be(2) + be(0x0100_0007) + [UInt8](repeating: 0, count: 16) + be(0x0100_000C) + [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(MachO.architectures(header: thinIntel), ["x86_64"])
        XCTAssertEqual(MachO.architectures(header: fat), ["x86_64", "arm64"])
        XCTAssertEqual(MachO.architectures(header: Data("#!/bin/sh".utf8)), [])
        let intelTool = folder.appendingPathComponent("intel"); try thinIntel.write(to: intelTool)
        let fatTool = folder.appendingPathComponent("fat"); try fat.write(to: fatTool)
        // --applicationpath: offered up to 10.13, deprecated from 10.14 (text taken from Apple's tools).
        let sierraTool = folder.appendingPathComponent("cim-sierra"), mojaveTool = folder.appendingPathComponent("cim-mojave")
        try Data("Usage: createinstallmedia --volume <path>\n--applicationpath, A path to copy of the OS installer application".utf8).write(to: sierraTool)
        try Data("WARNING: \"--applicationpath\" is deprecated in macOS 10.14 and greater.\n--volume, A path".utf8).write(to: mojaveTool)
        XCTAssertTrue(LegacyInstaller.needsApplicationPath(tool: sierraTool))
        XCTAssertFalse(LegacyInstaller.needsApplicationPath(tool: mojaveTool))
        XCTAssertFalse(LegacyInstaller.needsApplicationPath(tool: thinIntelTool(folder)))
        let job = TerminalJob(directory: folder.appendingPathComponent("job"))
        XCTAssertTrue(job.usbRootCommand(safety: "true", mount: "/Volumes/U", setup: nil, tool: "/A/cim", volume: "/Volumes/U", application: "/Applications/Install macOS Sierra.app")
            .contains("--volume '/Volumes/U' --applicationpath '/Applications/Install macOS Sierra.app' --nointeraction"))
        XCTAssertFalse(job.usbRootCommand(safety: "true", mount: "/Volumes/U", setup: nil, tool: "/A/cim", volume: "/Volumes/U").contains("applicationpath"))
        // Launch probe: a tool killed by SIGKILL at start counts as blocked; one that exits normally does not.
        let killed = folder.appendingPathComponent("killed.sh"), fine = folder.appendingPathComponent("fine.sh")
        try Data("#!/bin/sh\nkill -9 $$\n".utf8).write(to: killed); try Data("#!/bin/sh\nexit 1\n".utf8).write(to: fine)
        for tool in [killed, fine] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path) }
        XCTAssertTrue(MachO.killedAtLaunch(killed)); XCTAssertFalse(MachO.killedAtLaunch(fine))
        XCTAssertFalse(MachO.killedAtLaunch(folder.appendingPathComponent("missing")))
    }
    func testSerialLookup() throws {
        XCTAssertEqual(SerialLookup.configCode(for: " c02abc12hv2r "), "HV2R")
        XCTAssertEqual(SerialLookup.configCode(for: "W8812345DHJ"), "DHJ")
        XCTAssertNil(SerialLookup.configCode(for: "LWV6G7C61M"))
        XCTAssertTrue(SerialLookup.isRandomized("lwv6g7c61m"))
        XCTAssertNil(SerialLookup.url(for: "A&B"))
        XCTAssertEqual(SerialLookup.modelName(fromResponse: "<root><name>CPU Name</name><configCode>MacBook Air (M1, 2020)</configCode></root>"), "MacBook Air (M1, 2020)")
        XCTAssertNil(SerialLookup.modelName(fromResponse: "<root><error>0009</error></root>"))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MacOSStudio/Resources/models.json")
        let models = try JSONDecoder().decode([MacModel].self, from: Data(contentsOf: url))
        func names(_ apple: String) -> [String] { SerialLookup.matches(for: apple, in: models).map(\.name) }
        XCTAssertEqual(names("MacBook Air (M1, 2020)"), ["MacBook Air (13\", 2020, M1)"])
        XCTAssertEqual(names("MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)"), ["MacBook Pro (13\" & 15\", 2017)"])
        XCTAssertEqual(names("iMac (27-inch, Mid 2011)"), ["iMac (21.5\" & 27\", Late 2009 – Mid 2011)"])
        XCTAssertEqual(names("MacBook Pro (13-inch, 2020, Four Thunderbolt 3 ports)"), ["MacBook Pro (13\", 2020, Intel, 2 & 4 Thunderbolt 3)"])
        XCTAssertEqual(names("Mac mini (Late 2014)"), ["Mac mini (Late 2014)"])
        XCTAssertTrue(names("Apple Watch").isEmpty)
    }
    func testAppleCatalog() throws {
        let catalog: [String: Any] = ["Products": [
            "142-50055": ["Packages": [["URL": "https://swcdn.apple.com/x/MajorOSInfo.pkg", "Size": 5],
                                       ["URL": "https://swcdn.apple.com/x/InstallAssistant.pkg", "Size": 17807147403, "Digest": "33D474B5F2819530C7C730F881CD1089B027B913"]],
                          "Distributions": ["English": "https://swdist.apple.com/x/142-50055.English.dist"]],
            "evil": ["Packages": [["URL": "https://example.com/InstallAssistant.pkg", "Size": 1]],
                     "Distributions": ["English": "https://swdist.apple.com/x.dist"]],
            "061-legacy": ["Packages": [["URL": "https://swcdn.apple.com/l/BaseSystem.dmg", "Size": 500, "IntegrityDataURL": "https://swcdn.apple.com/l/BaseSystem.dmg.integrityDataV1"],
                                        ["URL": "https://swcdn.apple.com/l/InstallESDDmg.pkg", "Size": 7000, "IntegrityDataURL": "https://swcdn.apple.com/l/InstallESDDmg.pkg.integrityDataV1"],
                                        ["URL": "https://swcdn.apple.com/l/OSInstall.mpkg", "Size": 9],
                                        ["URL": "https://swcdn.apple.com/l/BaseSystem.chunklist", "Size": 2],
                                        ["URL": "https://swcdn.apple.com/l/InstallAssistantAuto.pkg", "Size": 10]],
                           "Distributions": ["English": "https://swdist.apple.com/l.dist"]],
            "061-noBase": ["Packages": [["URL": "https://swcdn.apple.com/n/InstallESDDmg.pkg", "Size": 7000],
                                        ["URL": "https://swcdn.apple.com/n/InstallAssistantAuto.pkg", "Size": 10]],
                           "Distributions": ["English": "https://swdist.apple.com/n.dist"]],
            "update": ["Packages": [["URL": "https://swcdn.apple.com/x/Update.pkg", "Size": 1]],
                       "Distributions": ["English": "https://swdist.apple.com/y.dist"]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: catalog, format: .xml, options: 0)
        let products = AppleCatalog.products(fromCatalog: data)
        XCTAssertEqual(products.map(\.id), ["061-legacy", "142-50055"])
        let legacy = products[0]
        XCTAssertTrue(legacy.legacy)
        XCTAssertEqual(legacy.parts.map(\.name), ["InstallAssistantAuto.pkg", "InstallESDDmg.pkg", "BaseSystem.dmg", "BaseSystem.chunklist"])
        XCTAssertEqual(legacy.bytes, 7512)
        XCTAssertEqual(legacy.package.lastPathComponent, "InstallAssistantAuto.pkg")
        XCTAssertEqual(legacy.parts[1].integrity?.lastPathComponent, "InstallESDDmg.pkg.integrityDataV1")
        XCTAssertNil(legacy.parts[0].integrity)
        let modern = products[1]
        XCTAssertFalse(modern.legacy)
        XCTAssertEqual(modern.bytes, 17807147403)
        let catalina = try XCTUnwrap(AppleCatalog.describe(distribution: "<title>SU_TITLE</title><key>BUILD</key><string>19H15</string><key>VERSION</key><string>10.15.7</string>"))
        XCTAssertEqual(catalina.title, "macOS Catalina")
        XCTAssertEqual(AppleCatalog.marketingName(version: "10.13.6"), "macOS High Sierra")
        XCTAssertEqual(AppleCatalog.marketingName(version: "26.1"), "macOS Tahoe")
        XCTAssertNil(AppleCatalog.marketingName(version: "99.0"))
        let dist = "<title>macOS 27 Golden Gate</title><auxinfo><dict>\n<key>BUILD</key>\n<string>26B123</string>\n<key>VERSION</key>\n<string>27.2</string></dict></auxinfo>"
        let info = try XCTUnwrap(AppleCatalog.describe(distribution: dist))
        XCTAssertEqual(info.title, "macOS 27 Golden Gate"); XCTAssertEqual(info.version, "27.2"); XCTAssertEqual(info.build, "26B123")
        XCTAssertNil(AppleCatalog.describe(distribution: "<key>VERSION</key><string>27; rm</string><key>BUILD</key><string>X</string>"))
        let offered = [Installer(title: "macOS Sequoia", version: "15.7", build: "A", bytes: 1)]
        let fromCatalog = [Installer(title: "macOS Sequoia", version: "15.7", build: "A", bytes: 1, packageURL: modern.package, packageParts: modern.parts, offeredForThisMac: false),
                           Installer(title: "macOS 27 Golden Gate", version: "27.2", build: "26B123", bytes: 2, packageURL: modern.package, offeredForThisMac: false),
                           Installer(title: "macOS Catalina", version: "10.15.7", build: "19H15", bytes: 3, packageURL: legacy.package, packageParts: legacy.parts, offeredForThisMac: false)]
        let merged = AppleCatalog.merge(offered: offered, catalog: fromCatalog)
        XCTAssertEqual(merged.map(\.version), ["27.2", "15.7", "10.15.7"])
        XCTAssertFalse(merged[0].offeredForThisMac)
        XCTAssertTrue(merged[1].offeredForThisMac)
        XCTAssertNotNil(merged[1].packageURL)
        XCTAssertEqual(merged[1].packageParts, modern.parts)
        XCTAssertFalse(merged[1].assembledFromParts)
        XCTAssertTrue(merged[2].assembledFromParts)
        // gzip round trip using the system tool
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("c.plist")
        try data.write(to: plain)
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip"); zip.arguments = ["-k", plain.path]
        try zip.run(); zip.waitUntilExit()
        let gz = try Data(contentsOf: plain.appendingPathExtension("gz"))
        XCTAssertEqual(try Gzip.decompress(gz), data)
        // FEXTRA header with XLEN 0x01FE: length must be read as one 16-bit value.
        var extra = [UInt8](gz)
        extra[3] |= 0x04
        extra.insert(contentsOf: [0xFE, 0x01] + [UInt8](repeating: 0x41, count: 0x01FE), at: 10)
        XCTAssertEqual(try Gzip.decompress(Data(extra)), data)
    }
    func testCatalogSortAndUnits() {
        let text = "* Title: macOS Sonoma, Version: 14.7, Size: 1024KiB, Build: A\n* Title: macOS Sequoia, Version: 15.7.2, Size: 2048 KiB, Build: B, Deferred: NO"
        let items = Installer.parse(text)
        XCTAssertEqual(items.map(\.version), ["15.7.2", "14.7"])
        XCTAssertEqual(items[0].bytes, 2097152)
        XCTAssertTrue(Installer.parse("No installers").isEmpty)
    }
    func testHostRelation() {
        func r(_ v: String, _ b: String) -> HostRelation { HostSystem.relation(version: v, build: b, hostVersion: "27.2.1", hostBuild: "26B131") }
        XCTAssertEqual(r("27.2.1", "26B131"), .installed)
        XCTAssertEqual(r("27.2.1", "26B8132"), .sameVersion)
        XCTAssertEqual(r("27.2", "26B8125"), .olderThanHost)
        XCTAssertEqual(r("26.4", "25E1"), .olderThanHost)
        XCTAssertEqual(r("27.3", "26C1"), .other)
        XCTAssertEqual(r("Manuell", "X"), .other)
        XCTAssertEqual(HostSystem.relation(version: "27.2", build: "A", hostVersion: "27.2.0", hostBuild: ""), .sameVersion)
        XCTAssertFalse(HostSystem.build.isEmpty)
        XCTAssertEqual(HostSystem.relation(version: HostSystem.version, build: HostSystem.build), .installed)
    }
    func testBuildTargets() {
        let dist = "var supportedBoardIDs = [];\nvar supportedDeviceIDs = ['K114cAP', 'K116cAP', 'J833ctAP', 'bad id!', 'K114cAP'];"
        XCTAssertEqual(AppleCatalog.supportedDevices(distribution: dist), ["k114cap", "k116cap", "j833ctap"])
        XCTAssertEqual(AppleCatalog.supportedDevices(distribution: "var supportedBoardIDs = ['Mac-1E7E29AD0135F9BC'];"), ["mac-1e7e29ad0135f9bc"])
        XCTAssertEqual(AppleCatalog.supportedDevices(distribution: "<installer-gui-script/>"), [])
        let json = Data(#"""
            [{"name":"MacBook Pro (14-inch, M5 Max)","type":"MacBook Pro","board":["K114cAP"],"identifier":["Mac17,11"]},
            {"name":"MacBook Pro (16-inch, M5 Max)","type":"MacBook Pro","board":["K116cAP"],"identifier":["Mac17,10"]},
            {"name":"MacBook Pro (14-inch, M5 Pro)","type":"MacBook Pro","board":["K114sAP"],"identifier":["Mac17,13"]},
            {"name":"iMac (24-inch, M6)","type":"iMac","board":["J833ctAP"],"identifier":["Mac18,2"]},
            {"name":"iPhone 20","type":"iPhone","board":["D99AP"],"identifier":["iPhone20,1"]},
            {"name":"Broken","type":"Mac","board":["X1AP"],"identifier":["NotAMac"]},
            {"name":"Mac mini (M6)","type":"Mac mini","board":"J773gAP","identifier":"Mac18,5"}]
            """#.utf8)
        let table = MacBoards.table(fromAppleDB: json)
        XCTAssertEqual(Set(table.keys), ["k114cap", "k116cap", "k114sap", "j833ctap", "j773gap"])   // single strings too
        XCTAssertEqual(table["j833ctap"]?.identifiers, ["Mac18,2"])
        XCTAssertNil(MacBoards.summary(for: ["unknown"], in: table))
        XCTAssertEqual(MacBoards.summary(for: ["J833ctAP"], in: table), .names(["iMac (24-inch, M6)"]))
        XCTAssertEqual(MacBoards.summary(for: ["k114cap", "j833ctap"], in: table), .names(["iMac (24-inch, M6)", "MacBook Pro (14-inch, M5 Max)"]))
        XCTAssertEqual(MacBoards.summary(for: ["k114cap", "k116cap", "k114sap", "j833ctap"], in: table), .types([("MacBook Pro", 3), ("iMac", 1)]))
        XCTAssertEqual(MacBoards.summary(for: ["k114cap", "k116cap", "k114sap"], in: table), .types([("MacBook Pro", 3)]))

        func item(_ build: String, offered: Bool = false, devices: Int = 0, version: String = "27.2.1") -> Installer {
            Installer(title: "macOS 27", version: version, build: build, offeredForThisMac: offered, supportedDevices: Array(repeating: "x", count: devices))
        }
        let groups = InstallerGroup.groups([item("26B8132", devices: 4), item("26B7131", devices: 2), item("26B131", devices: 60),
                                            item("26B8125", devices: 4, version: "27.2"), item("26B123", devices: 60, version: "27.2")], hostBuild: "26B131")
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].primary.build, "26B131")
        XCTAssertEqual(groups[0].others.map(\.build), ["26B8132", "26B7131"])
        XCTAssertEqual(groups[1].primary.build, "26B123")
        XCTAssertEqual(InstallerGroup.groups([item("A", devices: 60), item("B", offered: true, devices: 2)], hostBuild: "Z")[0].primary.build, "B")
        let merged = AppleCatalog.merge(offered: [Installer(title: "macOS 27", version: "27.2.1", build: "26B131")],
                                        catalog: [item("26B131", devices: 3)])
        XCTAssertEqual(merged[0].supportedDevices.count, 3)
    }
    func testLoginTokenStore() throws {
        XCTAssertEqual(LoginTokenStore.addCommand(token: "aZ.1", account: "https://x|a\"b\\c", service: "OS Studio", keychain: nil),
                       "add-generic-password -U -X 615a2e31 -a \"https://x|a\\\"b\\\\c\" -s \"OS Studio\"\n")
        // Line breaks must not smuggle in a second command; odd tokens are refused, not altered
        XCTAssertTrue(LoginTokenStore.addCommand(token: "t", account: "a\ndelete-keychain", service: "s", keychain: nil) == nil)
        XCTAssertTrue(LoginTokenStore.addCommand(token: "t t", account: "a", service: "s", keychain: nil) == nil)
        XCTAssertTrue(LoginTokenStore.addCommand(token: String(repeating: "x", count: 2500), account: "a", service: "s", keychain: nil) == nil)
    }
    func testChromeExtension() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("studio-ext-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MacOSStudio/Resources/ChromeExtensions")
        let all = ChromeExtension.all(in: bundled)
        XCTAssertEqual(all.map(\.name), ["Basel Begleitschein", "GSX Termine → Kalender"])
        XCTAssertTrue(all.allSatisfy { !$0.version.isEmpty && FileManager.default.fileExists(atPath: $0.folder.appendingPathComponent("img/icon128.png").path) })
        XCTAssertTrue(all.first { $0.name == "GSX Termine → Kalender" }?.whatsNew.contains("Neu festgelegt") ?? false)
        let ext = try XCTUnwrap(all.first)
        XCTAssertFalse(ext.version.isEmpty)
        // Fresh install into a missing folder, then the same version is not "newer"
        let target = root.appendingPathComponent("Basel")
        try ext.install(to: target)
        XCTAssertEqual(ext.installedVersion(at: target), ext.version)
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("img/icon128.png").path))
        XCTAssertFalse(ext.isNewer(than: target))
        // An older copy is detected and replaced in place, stale files disappear
        let manifest = target.appendingPathComponent("manifest.json")
        let old = try String(contentsOf: manifest, encoding: .utf8).replacingOccurrences(of: "\"version\": \"\(ext.version)\"", with: "\"version\": \"0.9\"")
        try old.write(to: manifest, atomically: true, encoding: .utf8)
        try "x".write(to: target.appendingPathComponent("stale.js"), atomically: true, encoding: .utf8)
        XCTAssertTrue(ext.isNewer(than: target))
        try ext.install(to: target)
        XCTAssertEqual(ext.installedVersion(at: target), ext.version)
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("stale.js").path))
        // A folder with other content is never emptied
        let foreign = root.appendingPathComponent("Fremd")
        try fm.createDirectory(at: foreign, withIntermediateDirectories: true)
        try "wichtig".write(to: foreign.appendingPathComponent("notiz.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrows { try ext.install(to: foreign) }
        XCTAssertTrue(fm.fileExists(atPath: foreign.appendingPathComponent("notiz.txt").path))
        // ZIP export has manifest.json at the top level
        let zip = root.appendingPathComponent("ext.zip")
        try ext.exportZip(to: zip)
        let list = Process(); let pipe = Pipe()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); list.arguments = ["-Z1", zip.path]; list.standardOutput = pipe
        try list.run(); list.waitUntilExit()
        let names = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        XCTAssertTrue(names.contains("manifest.json"))
        XCTAssertEqual(ChromeExtension.compare("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(ChromeExtension.compare("1.3", "1.3.0"), .orderedSame)
    }

    func testMaintenance() throws {
        // Spotlight repair: user-level LaunchServices, root only for mdutil, cancel stops before anything runs.
        let cancelURL = URL(fileURLWithPath: "/tmp/x y/cancel")
        let repair = SpotlightRepair.rootCommand(cancelFile: cancelURL)
        XCTAssertTrue(repair.hasPrefix("if [ -e '/tmp/x y/cancel' ]"))
        XCTAssertTrue(repair.contains("/usr/bin/sudo -u \"$user\" '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister' -delete -r -domain local -domain system -domain user"))
        XCTAssertTrue(repair.contains("/usr/bin/mdutil -E /"))
        XCTAssertTrue(repair.contains("/usr/bin/killall -u \"$user\" Dock Finder SystemUIServer"))
        XCTAssertNil(SpotlightRepair.step(in: "Passwort:"))
        XCTAssertEqual(SpotlightRepair.step(in: "REPAIR-STEP 1 3\r\nfoo\nREPAIR-STEP 2 3\n"), 2)

        // Time Machine: names, listing, and the real delete command on a fake Backups.backupdb.
        XCTAssertFalse(TimeMachineBackups.valid("../x")); XCTAssertFalse(TimeMachineBackups.valid(".hidden")); XCTAssertFalse(TimeMachineBackups.valid("a/b"))
        XCTAssertTrue(TimeMachineBackups.valid("Kevins MacBook Pro"))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tm-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let db = root.appendingPathComponent("Volume/Backups.backupdb")
        let machine = db.appendingPathComponent("Alter Mac 'Test'")
        for snap in ["2024-01-01-120000", "2024-02-01-120000", "2024-03-01-120000"] {
            try fm.createDirectory(at: machine.appendingPathComponent(snap + "/Macintosh HD"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: machine.appendingPathComponent(snap + "/Macintosh HD/file"))
        }
        try fm.createSymbolicLink(atPath: machine.appendingPathComponent("Latest").path, withDestinationPath: "2024-03-01-120000")
        try fm.createDirectory(at: db.appendingPathComponent("Anderer Mac/2023-01-01-000000"), withIntermediateDirectories: true)
        try fm.createDirectory(at: db.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        XCTAssertEqual(try TimeMachineBackups.machines(in: db), [.init(name: "Alter Mac 'Test'", backups: 3), .init(name: "Anderer Mac", backups: 1)])
        XCTAssertEqual(TimeMachineBackups.databases(volumes: [root.appendingPathComponent("Volume"), root]).map(\.path), [db.path])
        XCTAssertNil(TimeMachineBackups.deleteCommand(database: db, machine: "../Anderer Mac", cancelFile: root.appendingPathComponent("cancel")))
        func run(_ command: String) throws -> (Int32, String) {
            let process = Process(); let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash"); process.arguments = ["-c", command]
            process.standardOutput = pipe; process.standardError = pipe
            try process.run(); process.waitUntilExit()
            return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        // Cancelled before the first backup: nothing deleted.
        let cancel = root.appendingPathComponent("cancel")
        try Data().write(to: cancel)
        let (cancelled, cancelOutput) = try run(try XCTUnwrap(TimeMachineBackups.deleteCommand(database: db, machine: "Alter Mac 'Test'", cancelFile: cancel)))
        XCTAssertEqual(cancelled, 130); XCTAssertTrue(cancelOutput.contains("TM-CANCEL"))
        XCTAssertEqual(try TimeMachineBackups.machines(in: db).first?.backups, 3)
        try fm.removeItem(at: cancel)
        // Full run: every backup, then the folder; the other computer stays.
        let (code, output) = try run(try XCTUnwrap(TimeMachineBackups.deleteCommand(database: db, machine: "Alter Mac 'Test'", cancelFile: cancel)))
        if code != 0 { print(output) }; XCTAssertEqual(code, 0)
        let progress = TimeMachineBackups.progress(in: output)
        XCTAssertEqual(progress.total, 3); XCTAssertEqual(progress.done, 3); XCTAssertTrue(progress.finished); XCTAssertEqual(progress.fraction, 1)
        XCTAssertFalse(fm.fileExists(atPath: machine.path))
        XCTAssertEqual(try TimeMachineBackups.machines(in: db).map(\.name), ["Anderer Mac"])
        // Missing folder: stops without changes.
        let (missing, _) = try run(try XCTUnwrap(TimeMachineBackups.deleteCommand(database: db, machine: "Gibt es nicht", cancelFile: cancel)))
        XCTAssertEqual(missing, TimeMachineBackups.missingExit)
        let partial = TimeMachineBackups.progress(in: "TM-TOTAL 4\nTM-STEP 1 4 2024-01-01\nTM-STEP 2 4 2024-02-01 x\n")
        XCTAssertEqual(partial.current, "2024-02-01 x"); XCTAssertEqual(partial.fraction, 0.25)
        XCTAssertTrue(TimeMachineBackups.progress(in: "TM-NOACCESS\n").noAccess)
        XCTAssertTrue(TimeMachineBackups.isAccessDenied(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        XCTAssertTrue(TimeMachineBackups.isAccessDenied(NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])))
        XCTAssertEqual(TerminalJob(directory: root, name: "Time-Machine: Backups/löschen").script.lastPathComponent, "Time-Machine Backupslöschen.command")
        // Exported scripts: valid syntax for their shell, same steps as in the app.
        for (script, shell) in [(MacTweaksScripts.spotlight, "/bin/bash"), (MacTweaksScripts.timeMachine, "/bin/zsh")] {
            XCTAssertTrue(script.hasPrefix("#!" + shell + "\n"))
            let file = root.appendingPathComponent(UUID().uuidString + ".sh")
            try Data(script.utf8).write(to: file)
            let check = Process(); check.executableURL = URL(fileURLWithPath: shell); check.arguments = ["-n", file.path]
            try check.run(); check.waitUntilExit()
            XCTAssertEqual(check.terminationStatus, 0)
        }
        XCTAssertTrue(MacTweaksScripts.spotlight.contains("lsregister -delete -r -domain local -domain system -domain user"))
        XCTAssertTrue(MacTweaksScripts.spotlight.contains("sudo /usr/bin/mdutil -E /"))
        XCTAssertTrue(MacTweaksScripts.timeMachine.contains("/Volumes/*/Backups.backupdb(N/)"))
        XCTAssertTrue(MacTweaksScripts.timeMachine.contains("sudo tmutil delete -p \"$TARGET/$s\""))
    }
    func testVersionValidation() {
        XCTAssertTrue(Installer.validVersion("15.7.2"))
        XCTAssertFalse(Installer.validVersion("15; touch /tmp/bad"))
        XCTAssertFalse(Installer.validVersion(""))
        XCTAssertTrue(MacModel.isSerialQuery("C02ABC123XYZ"))
        XCTAssertFalse(MacModel.isSerialQuery("A2337"))
        XCTAssertFalse(MacModel.isSerialQuery("MacBookAir10,1"))
        let data = Data(#"{"name":"MacBook Air","category":"MacBook Air","year":2020,"identifiers":["MacBookAir10,1"],"model_numbers":["A2337"],"cpu":"M1","hw_icon":"test","arch":"arm64","min_macos":"11","max_macos":"26","supported_versions":[],"notes":""}"#.utf8)
        let mac = try! JSONDecoder().decode(MacModel.self, from: data)
        XCTAssertTrue(mac.matches(query: "a2337"))
        XCTAssertTrue(mac.matches(query: "MacBookAir10,1"))
        XCTAssertFalse(mac.matches(query: "A2338"))
        // Home page and recommendation: newest macOS version, numeric per part.
        XCTAssertTrue(HostSystem.isNewer("26.1", than: "26.0.1"))
        XCTAssertTrue(HostSystem.isNewer("15.10", than: "15.9"))
        XCTAssertFalse(HostSystem.isNewer("15.7", than: "15.7.0"))
        XCTAssertFalse(HostSystem.isNewer("14.8", than: "15.0"))
        XCTAssertFalse(HostSystem.hardwareModel.isEmpty)
        XCTAssertFalse(HostSystem.build.isEmpty)
    }
    func testProgressAndMetrics() throws {
        var metrics = ProgressMetrics()
        let first = try XCTUnwrap(ProgressSample.parse("Installing: 10.0%\r"))
        let second = try XCTUnwrap(ProgressSample.parse("Installing: 20%"))
        XCTAssertNil(metrics.update(first, total: 10e9, time: 0).mbits)
        let next = metrics.update(second, total: 10e9, time: 10)
        XCTAssertEqual(next.bytes, 2e9)
        XCTAssertEqual(next.mbits, 800)
        let phase = try XCTUnwrap(ProgressSample.parse("Downloading: 30%"))
        XCTAssertNil(metrics.update(phase, total: 10e9, time: 20).mbits)
        metrics.reset()
        XCTAssertNil(metrics.update(second, total: 0, time: 30).bytes)
        XCTAssertNil(ProgressSample.parse("Scanning for installer"))
    }
    func testDiskValidationFailsClosed() throws {
        var info: [String: Any] = ["Internal": false, "MountPoint": "/Volumes/Test", "DeviceIdentifier": "disk4s1", "VolumeUUID": "ABC", "TotalSize": 32e9, "BusProtocol": "USB"]
        let target = try XCTUnwrap(ExternalDisk.validated(info))
        var container: [String: Any] = ["ContainerReference": "disk4", "APFSContainerUUID": "CONTAINER", "Volumes": [["DeviceIdentifier": "disk4s1", "APFSVolumeUUID": "ABC"]], "PhysicalStores": [["DeviceIdentifier": "disk3s2", "DiskUUID": "STORE"]]]
        var store: [String: Any] = ["DeviceIdentifier": "disk3s2", "DiskUUID": "STORE", "Internal": false, "BusProtocol": "USB"]
        let plan = try XCTUnwrap(USBPreparation(target: target, container: container, storeInfo: store))
        let shell = plan.shellCommand(name: "Test", mount: "/Volumes/Test")
        XCTAssertTrue(shell.contains("deleteContainer"))
        XCTAssertFalse(shell.contains("eraseDisk"))
        let syntax = Process()
        syntax.executableURL = URL(fileURLWithPath: "/bin/sh")
        syntax.arguments = ["-n", "-c", shell]
        try syntax.run(); syntax.waitUntilExit()
        XCTAssertEqual(syntax.terminationStatus, 0)
        store["Internal"] = true
        XCTAssertNil(USBPreparation(target: target, container: container, storeInfo: store))
        store["Internal"] = false
        container["Volumes"] = [["DeviceIdentifier": "disk4s1", "APFSVolumeUUID": "ABC"], ["DeviceIdentifier": "disk4s2", "APFSVolumeUUID": "OTHER"]]
        XCTAssertNil(USBPreparation(target: target, container: container, storeInfo: store))
        info["Internal"] = true
        XCTAssertNil(ExternalDisk.validated(info))
        info.removeValue(forKey: "Internal")
        XCTAssertNil(ExternalDisk.validated(info))
        info["Internal"] = false
        info["MountPoint"] = "/"
        XCTAssertNil(ExternalDisk.validated(info))
        info["MountPoint"] = "/Volumes/Test"
        info["BusProtocol"] = "PCI-Express"
        XCTAssertNil(ExternalDisk.validated(info))
    }
    func testLocalInstallerProtection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("StudioFixture-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Install macOS Test.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        XCTAssertNil(LocalInstaller.inspect(app.path))
        let tool = resources.appendingPathComponent("createinstallmedia")
        try Data("test fixture".utf8).write(to: tool)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let item = try XCTUnwrap(LocalInstaller.inspect(app.path))
        XCTAssertEqual(item.bytes, 12)
        XCTAssertNotNil(item.preparationIssue)
        let support = app.appendingPathComponent("Contents/SharedSupport")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        XCTAssertNotNil(LocalInstaller.preparationIssue(at: app.path))
        let payload = support.appendingPathComponent("SharedSupport.dmg")
        try Data().write(to: payload)
        XCTAssertNotNil(LocalInstaller.preparationIssue(at: app.path))
        try Data("fixture payload".utf8).write(to: payload)
        XCTAssertNil(LocalInstaller.preparationIssue(at: app.path))
        let target = Installer(title: "macOS Test", version: "15.7.2", build: "24G123")
        XCTAssertFalse(try XCTUnwrap(LocalInstaller.inspect(app.path)).matches(target))
        let metadata: [String: Any] = ["System Image Info": ["version": "15.7.2", "build": "24G123"]]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            .write(to: support.appendingPathComponent("InstallInfo.plist"))
        let identified = try XCTUnwrap(LocalInstaller.inspect(app.path))
        XCTAssertTrue(identified.matches(target))
        XCTAssertFalse(identified.matches(Installer(title: "macOS Test", version: "15.7.1", build: "24G123")))
        XCTAssertFalse(identified.matches(Installer(title: "macOS Test", version: "15.7.2", build: "24G999")))
        try Data().write(to: payload)
        XCTAssertFalse(try XCTUnwrap(LocalInstaller.inspect(app.path)).matches(target))
        try Data("fixture payload".utf8).write(to: payload)
        XCTAssertEqual(LocalInstaller.discover(roots: [root.path], known: [app.path]).count, 1)
        let alias = root.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: app)
        XCTAssertNil(LocalInstaller.inspect(alias.path))
        try Data("changed fixture".utf8).write(to: tool)
        var rejected = false
        do { try item.moveToTrash() } catch { rejected = true }
        XCTAssertTrue(rejected)
        XCTAssertTrue(fm.fileExists(atPath: app.path))
        let current = try XCTUnwrap(LocalInstaller.inspect(app.path))
        let owner = try current.authorizedOwnershipCommand(owner: 501)
        XCTAssertTrue(owner.hasSuffix("/usr/sbin/chown -R -P 501 " + shellQuote(app.path)))
        XCTAssertTrue(owner.hasPrefix("test ! -L " + shellQuote(app.path)))
        try Data("changed again".utf8).write(to: tool)
        var changedRejected = false
        do { _ = try current.authorizedOwnershipCommand(owner: 501) } catch { changedRejected = true }
        XCTAssertTrue(changedRejected)
        let refreshed = try XCTUnwrap(LocalInstaller.inspect(app.path))
        try refreshed.moveToTrash()
        XCTAssertFalse(fm.fileExists(atPath: app.path))
    }
    func testQuoting() {
        XCTAssertEqual(shellQuote("a'b"), "'a'\\''b'")
        XCTAssertEqual(shellQuote("$(touch /tmp/no)"), "'$(touch /tmp/no)'")
        XCTAssertEqual(appleScriptQuote("a\"b\\c"), "\"a\\\"b\\\\c\"")
    }
}

extension CoreTests {
    func testTerminalJob() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("studio-check-" + UUID().uuidString)
        let job = TerminalJob(directory: dir)
        defer { job.remove() }
        let text = job.scriptText(rootCommand: "echo 'it''s' && true", headline: "Test")
        XCTAssertTrue(text.hasPrefix("#!/bin/zsh\n"))
        XCTAssertTrue(text.contains("/usr/bin/sudo /usr/bin/script -q -F " + shellQuote(job.logFile.path) + " /bin/bash -c 'echo '\\''it'\\'''\\''s'\\'' && true'"))
        try job.write(rootCommand: "true", headline: "Test")
        let attrs = try FileManager.default.attributesOfItem(atPath: job.script.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o500)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertNil(job.exitStatus())
        XCTAssertTrue(text.contains("print -r -- \"$$\" > " + shellQuote(job.pidFile.path)))
        XCTAssertNil(job.shellRunning())                       // Terminal has not started the script yet
        try Data("\(getpid())\n".utf8).write(to: job.pidFile)
        XCTAssertEqual(job.shellRunning(), true)
        let ended = Process(); ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run(); ended.waitUntilExit()
        try Data("\(ended.processIdentifier)\n".utf8).write(to: job.pidFile)
        XCTAssertEqual(job.shellRunning(), false)              // Terminal window closed
        try Data("250\n".utf8).write(to: job.statusFile)
        XCTAssertEqual(job.exitStatus(), 250)
        var failed = false
        do { try job.write(rootCommand: "true", headline: "Test") } catch { failed = true }
        XCTAssertTrue(failed)
    }
    func testUSBRootCommand() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("studio-usb-" + UUID().uuidString)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("ro").path); try? fm.removeItem(at: root) }
        let mount = root.appendingPathComponent("Volume"), readOnly = root.appendingPathComponent("ro")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try fm.createDirectory(at: readOnly, withIntermediateDirectories: true)
        let tool = root.appendingPathComponent("fake-createinstallmedia")
        try Data("#!/bin/bash\necho 'Erasing disk: 0%... 100%'\nsleep 3\necho 'Install media now available'\n".utf8).write(to: tool)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func run(_ job: TerminalJob, mount: URL, cancelAfter: Double? = nil) async throws -> CommandResult {
            try fm.createDirectory(at: job.directory, withIntermediateDirectories: true)
            let command = job.usbRootCommand(safety: "true", mount: mount.path, setup: nil, tool: tool.path, volume: mount.path)
            if let delay = cancelAfter {
                Task { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)); job.requestCancel() }
            }
            return try await Command().run("/bin/bash", ["-c", command], timeout: 30)
        }
        let normal = try await run(TerminalJob(directory: root.appendingPathComponent("j1")), mount: mount)
        XCTAssertEqual(normal.status, 0)
        XCTAssertTrue(normal.output.contains("Install media now available"))
        XCTAssertFalse(fm.fileExists(atPath: mount.appendingPathComponent(".macOSStudio-Schreibtest").path))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        let denied = try await run(TerminalJob(directory: root.appendingPathComponent("j2")), mount: readOnly)
        XCTAssertEqual(denied.status, TerminalJob.noWriteAccessExit)
        XCTAssertFalse(denied.output.contains("Erasing"))
        let early = TerminalJob(directory: root.appendingPathComponent("j3"))
        try fm.createDirectory(at: early.directory, withIntermediateDirectories: true)
        early.requestCancel()
        let before = try await run(early, mount: mount)
        XCTAssertEqual(before.status, TerminalJob.cancelledExit)
        XCTAssertFalse(before.output.contains("Erasing"))
        let during = try await run(TerminalJob(directory: root.appendingPathComponent("j4")), mount: mount, cancelAfter: 1.2)
        XCTAssertEqual(during.status, TerminalJob.cancelledExit)
        XCTAssertTrue(during.output.contains("Erasing"))
        XCTAssertFalse(during.output.contains("Install media now available"))
        XCTAssertEqual(USBProgress.parse(during.output)?.step, "Wird abgebrochen")
    }
    func testUSBProgress() {
        XCTAssertNil(USBProgress.parse("Password:"))
        XCTAssertEqual(USBProgress.parse(USBProgress.checkMarker + "\n"), USBProgress(step: "Ziel-Laufwerk wird geprüft", percent: nil))
        let erase = "\u{04}\u{08}\u{08}" + USBProgress.startMarker + "\r\nReady to start.\r\nErasing disk: 0%... 10%... 30%... "
        XCTAssertEqual(USBProgress.parse(erase), USBProgress(step: "USB-Stick wird gelöscht", percent: 30))
        XCTAssertEqual(USBProgress.parse(erase + "100%\nMaking disk bootable...\n"), USBProgress(step: "USB-Stick wird bootfähig gemacht", percent: nil))
        XCTAssertEqual(USBProgress.parse(erase + "100%\nMaking disk bootable...\nCopying to disk: 0%... 10%... 40%"), USBProgress(step: "Installer wird auf den USB-Stick kopiert", percent: 40))
        XCTAssertEqual(USBProgress.parse("Copying to disk: 100%\nInstall media now available at \"/Volumes/X\""), USBProgress(step: "Fertig – USB-Stick ist bereit", percent: nil))
        XCTAssertEqual(USBProgress.clean("a\u{1B}[2Kb\rc"), "ab\nc")
    }
}

func thinIntelTool(_ folder: URL) -> URL { folder.appendingPathComponent("intel") }
final class LockedValue: @unchecked Sendable {
    private let lock = NSLock(); private var smallest = Int64.max
    func min(_ value: Int64) { lock.lock(); smallest = Swift.min(smallest, value); lock.unlock() }
    var value: Int64 { lock.lock(); defer { lock.unlock() }; return smallest }
}
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}
@main struct Checks {
    static func main() async throws {
        let tests = CoreTests()
        // Optional live check against a local test PocketBase (never the real server):
        // OSSTUDIO_PB_TEST=http://127.0.0.1:8099 OSSTUDIO_PB_A=a@x OSSTUDIO_PB_B=b@x OSSTUDIO_PB_PW=… swift run StudioChecks
        if let server = ProcessInfo.processInfo.environment["OSSTUDIO_PB_TEST"].flatMap(Workshop.serverURL) {
            try await workshopLive(server)
        }
        tests.testCatalogSortAndUnits()
        try tests.testAppleCatalog()
        try tests.testSerialLookup()
        try tests.testFirmwareCatalog()
        try tests.testIntegrityAndLegacyInstaller()
        try tests.testDeviceDiscovery()
        try tests.testDevicePhotos()
        tests.testDFUGuide()
        tests.testDeviceModeMatch()
        tests.testVDM()
        try tests.testSystemRescue()
        try tests.testRescueStick()
        try tests.testRescueCheck()
        try await tests.testImageWriter()
        tests.testFileVerify()
        try tests.testIPSWFlash()
        tests.testVersionValidation()
        tests.testHostRelation()
        tests.testBuildTargets()
        try tests.testMaintenance()
        try tests.testLoginTokenStore()
        try tests.testChromeExtension()
        try tests.testProgressAndMetrics()
        try tests.testDiskValidationFailsClosed()
        tests.testQuoting()
        try tests.testLocalInstallerProtection()
        try tests.testTerminalJob()
        tests.testUSBProgress()
        if ProcessInfo.processInfo.environment["STUDIO_LIVE"] == "1" {
            let (data, _) = try await URLSession.shared.data(from: AppleCatalog.url)
            let products = AppleCatalog.products(fromCatalog: try Gzip.decompress(data))
            XCTAssertTrue(products.count > 5)
            // Newest full installer names its Macs through AppleDB's board table.
            let boards = MacBoards.table(fromAppleDB: try await URLSession.shared.data(from: MacBoards.url).0)
            XCTAssertTrue(boards.count > 50)
            if let newest = products.last(where: { !$0.legacy }) {
                let dist = String(decoding: try await URLSession.shared.data(from: newest.distribution).0, as: UTF8.self)
                let devices = AppleCatalog.supportedDevices(distribution: dist)
                print("Live build targets: \(newest.id) → \(devices.count) IDs, \(MacBoards.names(for: devices, in: boards).count) named, summary \(String(describing: MacBoards.summary(for: devices, in: boards)))")
                if !devices.isEmpty { XCTAssertFalse(MacBoards.names(for: devices, in: boards).isEmpty) }
            }
            let (dist, _) = try await URLSession.shared.data(from: products.last!.distribution)
            let info = try XCTUnwrap(AppleCatalog.describe(distribution: String(decoding: dist, as: UTF8.self)))
            // Small signed Apple package from the same product: exercises download, size and signature check.
            let plist = try PropertyListSerialization.propertyList(from: try Gzip.decompress(data), format: nil) as! [String: Any]
            let product = (plist["Products"] as! [String: Any])[products.last!.id] as! [String: Any]
            let small = (product["Packages"] as! [[String: Any]]).first { ($0["URL"] as! String).hasSuffix("MajorOSInfo.pkg") }!
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pkg")
            defer { try? FileManager.default.removeItem(at: target) }
            let progressSeen = LockedFlag()
            _ = try await PackageDownload().run(URL(string: small["URL"] as! String)!, to: target) { written, _ in if written > 0 { progressSeen.set() } }
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: target.path)[.size] as! NSNumber).intValue, (small["Size"] as! NSNumber).intValue)
            let signature = try await Command().run("/usr/sbin/pkgutil", ["--check-signature", target.path], timeout: 60)
            XCTAssertTrue(signature.output.contains("signed Apple Software"))
            XCTAssertTrue(progressSeen.value)
            // Real 10.13–10.15 product: Apple's integrity data verifies the stub package, which expands to an installer app.
            if let old = products.first(where: { $0.legacy && $0.parts[0].integrity != nil }) {
                let stub = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pkg")
                let expanded = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: stub); try? FileManager.default.removeItem(at: expanded) }
                _ = try await PackageDownload().run(old.parts[0].url, to: stub) { _, _ in }
                let (integrity, _) = try await URLSession.shared.data(from: old.parts[0].integrity!)
                XCTAssertEqual(try XCTUnwrap(Chunklist.parse(integrity)).verify(stub), .ok)
                // Interrupted download: cancel after the first megabytes, continue from the resume data, same bytes as Apple's.
                let resumed = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pkg")
                defer { try? FileManager.default.removeItem(at: resumed) }
                let first = PackageDownload()
                let stopped = LockedFlag()
                do {
                    _ = try await first.run(old.parts[0].url, to: resumed) { written, _ in
                        if written > 1_000_000, !stopped.value { stopped.set(); first.cancel() }
                    }
                    XCTAssertTrue(false)                          // must not finish
                } catch { XCTAssertTrue((error as? URLError)?.code == .cancelled) }
                let data = try XCTUnwrap(first.resumeData)          // handed over before run() returns, no waiting
                let offset = LockedValue()
                _ = try await PackageDownload().run(old.parts[0].url, to: resumed, resumeFrom: data) { written, _ in offset.min(written) }
                XCTAssertTrue(offset.value > 1_000_000)               // continued, did not start over
                XCTAssertEqual(try XCTUnwrap(Chunklist.parse(integrity)).verify(resumed), .ok)
                let expand = try await Command().run("/usr/sbin/pkgutil", ["--expand-full", stub.path, expanded.path], timeout: 120)
                XCTAssertEqual(expand.status, 0)
                let app = try XCTUnwrap(LegacyInstaller.stubApp(inExpanded: expanded))
                let infoData = try Data(contentsOf: app.appendingPathComponent("Contents/SharedSupport/InstallInfo.plist"))
                let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as! [String: Any]
                XCTAssertEqual((info["Payload Image Info"] as? [String: Any])?["URL"] as? String, "InstallESD.dmg")
                print("Live legacy installer: \(old.id) → \(app.lastPathComponent), \(products.filter(\.legacy).count) older installers in catalog")
            }
            for image in AppleCatalog.diskImageInstallers {
                var head = URLRequest(url: image.packageURL!); head.httpMethod = "HEAD"
                let (_, response) = try await URLSession.shared.data(for: head)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertEqual(response.expectedContentLength, Int64(image.bytes))
            }
            // Every Mac in Apple's macOS restore list must be in the model database.
            let (macFeed, _) = try await URLSession.shared.data(from: URL(string: "https://mesu.apple.com/assets/macos/com_apple_macOSIPSW/com_apple_macOSIPSW.xml")!)
            let feed = try PropertyListSerialization.propertyList(from: macFeed, format: nil) as! [String: Any]
            let macIDs = Set(((feed["MobileDeviceSoftwareVersionsByVersion"] as? [String: Any]) ?? [:]).values
                .flatMap { (($0 as? [String: Any])?["MobileDeviceSoftwareVersions"] as? [String: Any] ?? [:]).keys })
                .filter { !$0.hasPrefix("VirtualMac") }
            let modelFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MacOSStudio/Resources/models.json")
            let knownMacs = Set(try JSONDecoder().decode([MacModel].self, from: Data(contentsOf: modelFile)).flatMap(\.identifiers))
            let missingMacs = macIDs.subtracting(knownMacs).sorted()
            print("Live Mac list: \(macIDs.count) Macs in Apple's macOS restore list, missing in database: \(missingMacs)")
            XCTAssertTrue(macIDs.count > 40 && missingMacs.isEmpty)
            XCTAssertEqual(Set(DeviceDiscovery.macs(fromRestoreFeed: macFeed).keys), macIDs)
            // Discovery against the real services: AppleDB names an iPad and a Mac like the built-in tables do.
            let (padJSON, _) = try await URLSession.shared.data(from: DeviceDiscovery.appleDBURL(for: "iPad19,2")!)
            XCTAssertEqual(DeviceDiscovery.displayName(try XCTUnwrap(DeviceDiscovery.record(fromAppleDB: padJSON, identifier: "iPad19,2"))), DeviceNames.name(for: "iPad19,2"))
            let (macJSON, _) = try await URLSession.shared.data(from: DeviceDiscovery.appleDBURL(for: "Mac18,2")!)
            let liveMac = DeviceDiscovery.macModel(identifier: "Mac18,2", record: try XCTUnwrap(DeviceDiscovery.record(fromAppleDB: macJSON, identifier: "Mac18,2")),
                                                   newestMacOS: DeviceDiscovery.macs(fromRestoreFeed: macFeed)["Mac18,2"] ?? "")
            print("Live discovery: Mac18,2 → \(liveMac.name), \(liveMac.category), \(liveMac.supported_versions)")
            XCTAssertEqual(liveMac.category, "iMac")
            let (answer, _) = try await URLSession.shared.data(from: SerialLookup.url(for: "HV2R")!)
            XCTAssertEqual(SerialLookup.modelName(fromResponse: String(decoding: answer, as: UTF8.self)), "MacBook Pro (13-inch, 2017, Four Thunderbolt 3 Ports)")
            let (firmwareData, _) = try await URLSession.shared.data(from: FirmwareCatalog.url)
            let firmware = FirmwareCatalog.parse((try? Gzip.decompress(firmwareData)) ?? firmwareData)
            XCTAssertTrue(firmware.count > 30)
            XCTAssertTrue(firmware.allSatisfy { $0.url.scheme == "https" })
            let unnamed = Set(firmware.flatMap(\.devices).filter { DeviceNames.name(for: $0).contains("-Modell") })
            print("Live firmware list: \(firmware.count) IPSWs, \(firmware.filter { $0.sha1 != nil }.count) with SHA-1, unnamed: \(unnamed.sorted())")
            var headings: [String: URL] = [:]
            for page in DevicePhotos.pages {
                var request = URLRequest(url: page); request.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
                let (html, _) = try await URLSession.shared.data(for: request)
                headings.merge(DevicePhotos.parse(html: String(decoding: html, as: UTF8.self))) { a, _ in a }
            }
            let ids = Set(firmware.flatMap(\.devices)).filter { !$0.hasPrefix("iPod") }
            let missing = ids.filter { id in DevicePhotos.heading(for: id).flatMap { headings[$0] } == nil }.sorted()
            print("Live device photos: \(headings.count) Apple photos, \(ids.count - missing.count)/\(ids.count) devices matched, missing: \(missing)")
            print("Live Apple catalog: \(products.count) full installers, e.g. \(info.title) \(info.version) (\(info.build))")
        }
        // Opt-in check against a real, expanded Apple disk image package (pkgutil --expand-full InstallOS.pkg <dir>).
        if let path = ProcessInfo.processInfo.environment["STUDIO_EXPANDED_DMG_PKG"] {
            let root = URL(fileURLWithPath: path)
            let appURL: URL
            if let contents = LegacyInstaller.diskImageContents(inExpanded: root) {
                try LegacyInstaller.assemble(app: contents.app, installESD: contents.esd); appURL = contents.app
            } else {                                              // assembled by an earlier run
                let payload = try XCTUnwrap(FileManager.default.enumerator(atPath: path)?.compactMap { $0 as? String }.first { $0.hasSuffix("Payload") })
                appURL = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(payload), includingPropertiesForKeys: nil).first { $0.pathExtension == "app" })
            }
            let contents = (app: appURL, esd: appURL)
            let local = try XCTUnwrap(LocalInstaller.inspect(contents.app.path))
            XCTAssertNil(local.preparationIssue)
            let image = try XCTUnwrap(AppleCatalog.diskImageInstallers.first { local.matches($0) })
            let tool = contents.app.appendingPathComponent("Contents/Resources/createinstallmedia")
            XCTAssertTrue(LegacyInstaller.needsApplicationPath(tool: tool))
            print("Real createinstallmedia killed at launch on this Mac: \(MachO.killedAtLaunch(tool))")
            print("Real disk image installer: \(contents.app.lastPathComponent) matches \(image.title) \(image.version), archs \(MachO.architectures(of: tool).sorted()), --applicationpath needed")
        }
        try await tests.testUSBRootCommand()
        let normal = try await Command().run("/usr/bin/printf", ["Installing: 42.5%%\rInstalling: 100%%"], timeout: 5)
        XCTAssertEqual(normal.status, 0)
        XCTAssertEqual(ProgressSample.parse(normal.output)?.percent, 100)
        let timeout = try await Command().run("/bin/sleep", ["10"], timeout: 0.1)
        XCTAssertTrue(timeout.timedOut)
        let cancelled = Command()
        cancelled.cancel()
        let stopped = try await cancelled.run("/bin/sleep", ["10"], timeout: 30)
        XCTAssertTrue(stopped.cancelled)
        XCTAssertFalse(stopped.timedOut)
        // Signing status (ipsw.me list): signed if any device of the firmware is signed; unknown devices give nil.
        let signing = SigningStatus.parse(Data(#"[{"identifier":"iPhone17,1","buildid":"24B156","signed":true},{"identifier":"iPhone17,2","buildid":"24B156","signed":false},{"identifier":"iPad16,3","buildid":"24B119","signed":false},{"bad":1}]"#.utf8))
        XCTAssertEqual(signing.count, 3)
        XCTAssertEqual(SigningStatus.status(devices: ["iPhone17,2", "iPhone17,1"], build: "24B156", in: signing), true)
        XCTAssertEqual(SigningStatus.status(devices: ["iPad16,3"], build: "24B119", in: signing), false)
        XCTAssertNil(SigningStatus.status(devices: ["iPhone99,1"], build: "24B156", in: signing))
        XCTAssertEqual(SigningStatus.url(version: "27.2.1")?.absoluteString, "https://api.ipsw.me/v4/ipsw/27.2.1")
        XCTAssertNil(SigningStatus.url(version: "27.2/../x"))
        XCTAssertTrue(SigningStatus.parse(Data("nope".utf8)).isEmpty)
        // History: newest first, capped, survives a round trip; CSV escapes separators, quotes and formulas.
        let older = HistoryEntry(date: Date(timeIntervalSince1970: 100), kind: .usb, title: "USB-Stick", success: true)
        let newer = HistoryEntry(date: Date(timeIntervalSince1970: 200), kind: .flash, title: "iPhone; 15", detail: "=1+1 \"x\"", success: false)
        var history = HistoryLog.adding(older, to: [])
        history = HistoryLog.adding(newer, to: history)
        XCTAssertEqual(history.map(\.id), [newer.id, older.id])
        XCTAssertEqual(HistoryLog.decode(HistoryLog.encode(history)), history)
        XCTAssertTrue(HistoryLog.decode(Data("kaputt".utf8)).isEmpty)
        var many: [HistoryEntry] = []
        for index in 0..<(HistoryLog.limit + 5) { many = HistoryLog.adding(HistoryEntry(date: Date(timeIntervalSince1970: Double(index)), kind: .tweaks, title: "\(index)", success: true), to: many) }
        XCTAssertEqual(many.count, HistoryLog.limit)
        XCTAssertEqual(many.first?.title, "\(HistoryLog.limit + 4)")
        let csv = HistoryLog.csv([newer], header: ["Datum", "Art", "Vorgang", "Details", "Ergebnis"], kindName: { $0.rawValue },
                                 resultName: { $0 ? "ok" : "Fehler" }, date: { _ in "d" })
        XCTAssertEqual(csv, "\u{FEFF}Datum;Art;Vorgang;Details;Ergebnis\r\nd;flash;\"iPhone; 15\";\"'=1+1 \"\"x\"\"\";Fehler\r\n")
        let forDevice = [HistoryEntry(kind: .flash, title: "a", detail: "ECID 0x12 · Fertig", success: true),
                         HistoryEntry(kind: .flash, title: "b", detail: "ECID 0x123 · Fertig", success: true),
                         HistoryEntry(kind: .repair, title: "c", detail: "ECID 0x12", success: false)]
        XCTAssertEqual(HistoryLog.entries(forECID: "0x12", in: forDevice).map(\.title), ["a", "c"])
        XCTAssertTrue(HistoryLog.entries(forECID: "", in: forDevice).isEmpty)
        // Mac health from system_profiler JSON: localized percent, internal drives only.
        let hardware = Data(#"{"SPHardwareDataType":[{"machine_name":"MacBook Air","machine_model":"Mac16,12","chip_type":"Apple M4","physical_memory":"16 GB","serial_number":"ABC123","activation_lock_status":"activation_lock_enabled"}]}"#.utf8)
        let power = Data(#"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_cycle_count":74,"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"89\u00a0%"},"sppower_battery_charge_info":{"sppower_battery_state_of_charge":94,"sppower_battery_is_charging":"FALSE"}},{"sppower_ac_charger_watts":"70"}]}"#.utf8)
        let nvme = Data(#"{"SPNVMeDataType":[{"_items":[{"device_model":"APPLE SSD AP0256Z","size_in_bytes":251000193024,"smart_status":"Verified","detachable_drive":"no"},{"device_model":"USB SSD","smart_status":"Failing","detachable_drive":"yes"}]}]}"#.utf8)
        let mac = MacHealth.parse(hardware: hardware, power: power, storage: [nvme])
        XCTAssertEqual(mac.modelIdentifier, "Mac16,12")
        XCTAssertEqual(mac.chip, "Apple M4")
        XCTAssertEqual(mac.serial, "ABC123")
        XCTAssertEqual(mac.activationLock, true)
        XCTAssertEqual(MacHealth.parse(hardware: Data(#"{"SPHardwareDataType":[{"activation_lock_status":"activation_lock_disabled"}]}"#.utf8), power: nil, storage: []).activationLock, false)
        XCTAssertTrue(mac.hasBattery)
        XCTAssertEqual(mac.cycleCount, 74)
        XCTAssertEqual(mac.maxCapacity, 89)
        XCTAssertEqual(mac.charge, 94)
        XCTAssertEqual(mac.charging, false)
        XCTAssertEqual(mac.batteryOK, true)
        XCTAssertEqual(mac.drives.map(\.name), ["APPLE SSD AP0256Z"])
        XCTAssertEqual(mac.drivesOK, true)
        let desktop = MacHealth.parse(hardware: nil, power: Data(#"{"SPPowerDataType":[{"sppower_ac_charger_watts":"0"}]}"#.utf8), storage: [Data("x".utf8)])
        XCTAssertFalse(desktop.hasBattery)
        XCTAssertNil(desktop.activationLock)
        XCTAssertNil(desktop.batteryOK)
        XCTAssertNil(desktop.drivesOK)
        XCTAssertTrue(DownloadRetry.isTransient(URLError(.networkConnectionLost)))
        XCTAssertTrue(DownloadRetry.isTransient(URLError(.notConnectedToInternet)))
        XCTAssertFalse(DownloadRetry.isTransient(URLError(.cancelled)))
        XCTAssertFalse(DownloadRetry.isTransient(NSError(domain: "PackageDownload", code: 404)))
        // Firmware sharing in the network: only plain IPSW names, no way out of the folder.
        typealias Share = FirmwareShareProtocol
        XCTAssertTrue(Share.isSharable("iPhone17,1_27.2.1_24C101_Restore.ipsw"))
        for bad in ["", "a.zip", ".hidden.ipsw", "../x.ipsw", "a/b.ipsw", "a\\b.ipsw", "x.ipsw.download", "a\u{0}.ipsw"] { XCTAssertFalse(Share.isSharable(bad)) }
        XCTAssertEqual(Share.parseRequest("GET /list HTTP/1.1\r\nHost: x")?.request, .list)
        XCTAssertEqual(Share.parseRequest("GET /ipsw/A%20B.ipsw HTTP/1.1")?.request, .file("A B.ipsw"))
        XCTAssertEqual(Share.parseRequest("GET /ipsw/..%2Fsecret.ipsw HTTP/1.1")?.request, .notFound)
        XCTAssertEqual(Share.parseRequest("GET /ipsw/%2E%2E%2F%2E%2E%2Fetc%2Fpasswd HTTP/1.1")?.request, .notFound)
        XCTAssertEqual(Share.parseRequest("POST /list HTTP/1.1")?.request, .notFound)
        XCTAssertEqual(Share.parseRequest("HEAD /list HTTP/1.1")?.method, "HEAD")
        XCTAssertNil(Share.parseRequest("GET /list"))
        XCTAssertEqual(Share.parseRequest(Share.path(for: "iPad 1#?.ipsw").isEmpty ? "" : "GET \(Share.path(for: "iPad 1#?.ipsw")) HTTP/1.1")?.request, .file("iPad 1#?.ipsw"))
        let head = String(decoding: Share.responseHead(status: 200, length: 42), as: UTF8.self)
        XCTAssertEqual(Share.parseResponseHead(String(head.dropLast(4)))?.status, 200)
        XCTAssertEqual(Share.parseResponseHead(String(head.dropLast(4)))?.length, 42)
        XCTAssertEqual(Share.parseResponseHead("HTTP/1.1 404 Not Found\r\ncontent-length: 0")?.status, 404)
        let shareDir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shareDir) }
        try Data("ipsw".utf8).write(to: shareDir.appendingPathComponent("A.ipsw"))
        try Data("half".utf8).write(to: shareDir.appendingPathComponent("B.ipsw.download"))
        try Data().write(to: shareDir.appendingPathComponent("Empty.ipsw"))
        try Data("secret".utf8).write(to: shareDir.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(at: shareDir.appendingPathComponent("Link.ipsw"), withDestinationURL: shareDir.appendingPathComponent("notes.txt"))
        XCTAssertEqual(Share.entries(in: shareDir), [Share.Entry(name: "A.ipsw", size: 4)])
        XCTAssertEqual(Share.file(named: "A.ipsw", in: shareDir)?.size, 4)
        XCTAssertNil(Share.file(named: "Link.ipsw", in: shareDir))
        XCTAssertNil(Share.file(named: "notes.txt", in: shareDir))
        // Installer sharing: only "Install ….app" names, stream head without Content-Length.
        XCTAssertTrue(Share.isInstallerName("Install macOS Sequoia.app"))
        for bad in ["", "Install macOS.pkg", "Safari.app", ".Install macOS.app", "Install ../x.app", "Install a/b.app", "Install a\u{7F}.app"] { XCTAssertFalse(Share.isInstallerName(bad)) }
        XCTAssertEqual(Share.parseRequest("GET /installers HTTP/1.1")?.request, .installers)
        XCTAssertEqual(Share.parseRequest("GET \(Share.path(forInstaller: "Install macOS Sequoia.app")) HTTP/1.1")?.request, .installer("Install macOS Sequoia.app"))
        XCTAssertEqual(Share.parseRequest("GET /installer/Install%20..%2F..%2Fetc.app HTTP/1.1")?.request, .notFound)
        XCTAssertEqual(Share.parseRequest("GET /installer/Safari.app HTTP/1.1")?.request, .notFound)
        let stream = String(decoding: Share.streamHead(contentSize: 12_345), as: UTF8.self)
        XCTAssertNil(Share.parseResponseHead(String(stream.dropLast(4)))?.length)
        XCTAssertEqual(Share.header("x-content-size", in: String(stream.dropLast(4))), "12345")
        let asked = String(decoding: Share.request(path: "/installers", from: "Mac mini\r\nEvil: 1"), as: UTF8.self)
        XCTAssertEqual(Share.clientName(in: String(asked.dropLast(4))), "Mac miniEvil: 1")
        XCTAssertFalse(asked.contains("\r\nEvil"))
        XCTAssertNil(Share.clientName(in: String(String(decoding: Share.request(path: "/list"), as: UTF8.self).dropLast(4))))
        // Workshop database: records, dates, server address, errors, upload body.
        let loanJSON = #"{"id":"l1","collectionId":"c9","device":"Leih-iPhone","serial":"F2","borrower_name":"Erika","borrower_phone":"","lent_at":"2026-12-01 09:00:00.000Z","due_at":"2026-12-05 12:00:00.000Z","returned_at":"","document":["vertrag_ab12cd34ef.pdf"],"note":""}"#
        let loan = try JSONDecoder().decode(Workshop.Loaner.self, from: Data(loanJSON.utf8))
        XCTAssertTrue(loan.isOpen); XCTAssertEqual(loan.documents, ["vertrag_ab12cd34ef.pdf"]); XCTAssertEqual(loan.collectionId, "c9")
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertTrue(loan.isOverdue(now: Workshop.date("2026-12-06 08:00:00.000Z")!, calendar: utc))
        XCTAssertFalse(loan.isOverdue(now: Workshop.date("2026-12-05 23:00:00.000Z")!, calendar: utc))
        var back = loan; back.returnedAt = Date(); XCTAssertFalse(back.isOverdue(now: .distantFuture, calendar: utc))
        let single = try JSONDecoder().decode(Workshop.Loaner.self, from: Data(#"{"id":"l2","document":"a.pdf","returned_at":"2026-12-02 10:00:00Z"}"#.utf8))
        XCTAssertEqual(single.documents, ["a.pdf"]); XCTAssertFalse(single.isOpen)
        XCTAssertEqual(Workshop.string(Workshop.date("2026-12-01 09:00:00.000Z")), "2026-12-01 09:00:00.000Z")
        XCTAssertEqual(Workshop.string(nil), ""); XCTAssertNil(Workshop.date("")); XCTAssertNil(Workshop.date("gestern"))
        XCTAssertEqual(loan.fields["returned_at"] as? String, "")
        let note = try JSONDecoder().decode(Workshop.Note.self, from: Data(#"{"id":"n1","title":"Fehler 4013","body":"Anderes Kabel","model":"iPhone 12","error_code":"4013","author":"Werkstatt","updated":"2026-12-09 10:00:00.000Z"}"#.utf8))
        XCTAssertTrue(note.matches("kabel")); XCTAssertTrue(note.matches("4013")); XCTAssertTrue(note.matches(" ")); XCTAssertFalse(note.matches("Akku"))
        XCTAssertNotNil(note.updated)
        XCTAssertEqual(Workshop.serverURL("100.1.2.3:8095/")?.absoluteString, "http://100.1.2.3:8095")
        XCTAssertEqual(Workshop.serverURL(" https://db.example.com ")?.absoluteString, "https://db.example.com")
        XCTAssertEqual(Workshop.serverURL("werkstatt.example.com")?.absoluteString, "https://werkstatt.example.com")
        XCTAssertEqual(Workshop.loginIdentity(" Nürnberg "), "nuernberg@kseitz.com")
        XCTAssertTrue(Workshop.sameModel("13 Pro", "iPhone 13 Pro")); XCTAssertTrue(Workshop.sameModel("iPhone 13 Pro (A2638)", "Apple iPhone13 Pro"))
        XCTAssertFalse(Workshop.sameModel("iPhone 13", "iPhone 13 Pro")); XCTAssertFalse(Workshop.sameModel(" ", " "))
        XCTAssertEqual(Workshop.locationDisplayName("nuernberg"), "Nürnberg"); XCTAssertEqual(Workshop.locationDisplayName("erlangen@kseitz.com"), "Erlangen")
        XCTAssertEqual(Workshop.locationDisplayName("Nürnberg"), "Nürnberg")
        XCTAssertEqual(Workshop.loginIdentity("Erlangen"), "erlangen@kseitz.com")
        XCTAssertEqual(Workshop.loginIdentity("Bad Tölz"), "badtoelz@kseitz.com")
        XCTAssertEqual(Workshop.loginIdentity("Someone@Example.com"), "Someone@Example.com")
        XCTAssertEqual(Workshop.loginIdentity("  "), "")
        XCTAssertEqual(Workshop.serverURL(Workshop.defaultServer)?.absoluteString, "https://werkstatt.kseitz.com")
        XCTAssertEqual(Workshop.serverURL("macserver.local")?.absoluteString, "http://macserver.local")
        XCTAssertEqual(Workshop.serverURL("192.168.178.38")?.absoluteString, "http://192.168.178.38")
        XCTAssertEqual(Workshop.serverURL("example.com:8095")?.absoluteString, "http://example.com:8095")
        for bad in ["", "ftp://x", "http://", "http://x/api", "://x"] { XCTAssertNil(Workshop.serverURL(bad)) }
        XCTAssertEqual(Workshop.errorMessage(Data(#"{"message":"Failed to create record.","data":{"model":{"message":"Cannot be blank."}}}"#.utf8)), "Failed to create record. model: Cannot be blank.")
        XCTAssertNil(Workshop.errorMessage(Data("nope".utf8)))
        XCTAssertTrue(Workshop.Failure.http(401, nil).isUnauthorized); XCTAssertFalse(Workshop.Failure.http(404, nil).isUnauthorized)
        let body = String(decoding: Workshop.multipart(field: "document+", fileName: "Ver\"trag\r\n.pdf", mimeType: "application/pdf", data: Data("PDF".utf8), boundary: "B"), as: UTF8.self)
        XCTAssertTrue(body.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"document+\"; filename=\"Ver'trag.pdf\""))
        XCTAssertTrue(body.hasSuffix("PDF\r\n--B--\r\n"))
        XCTAssertEqual(Workshop.mimeType(for: "Scan.HEIC"), "image/heic"); XCTAssertEqual(Workshop.mimeType(for: "x"), "application/octet-stream")
        let account = try Workshop.Client.auth(Data(#"{"token":"T","record":{"id":"u1","email":"erlangen@x.de","name":"Erlangen"}}"#.utf8))
        XCTAssertEqual(account, Workshop.Account(token: "T", id: "u1", name: "Erlangen"))
        XCTAssertEqual(try Workshop.Client.auth(Data(#"{"token":"T","record":{"id":"u2","email":"n@x.de","name":""}}"#.utf8)).name, "n@x.de")
        XCTAssertThrows { _ = try Workshop.Client.auth(Data(#"{"token":"T","record":{}}"#.utf8)) }
        XCTAssertEqual(try JSONDecoder().decode(Workshop.Note.self, from: Data(#"{"id":"n2","location":"u1"}"#.utf8)).locationId, "u1")
        XCTAssertEqual(Workshop.Client(server: URL(string: "http://h:1")!).url("/api/x", query: [.init(name: "sort", value: "-a,b")]).absoluteString, "http://h:1/api/x?sort=-a,b")
        print("36 Swift test groups passed: SystemRescue, rescue stick and reports, image writer, login token store, local installers/trash, catalog, Apple catalog/gzip, integrity data/legacy installer, device discovery, serial lookup, firmware list, device photos, DFU guide, DFU/recovery matching, VDM, file verify, IPSW flasher, versions, host macOS, build targets/groups, MacTweaks tools/scripts, Chrome extension, metrics, disk protection, quoting, terminal job, USB progress, USB root command, output, timeout, cancellation, signing status, history/retry, Mac health/activation lock, firmware and installer sharing, workshop database")
    }
}

/// Live round trip: sign-in, create/list/update/attach/download/delete, and that one location can't see the other's records.
func workshopLive(_ server: URL) async throws {
    let env = ProcessInfo.processInfo.environment
    let pw = try XCTUnwrap(env["OSSTUDIO_PB_PW"])
    let a = try await Workshop.Client(server: server).login(email: try XCTUnwrap(env["OSSTUDIO_PB_A"]), password: pw)
    let b = try await Workshop.Client(server: server).login(email: try XCTUnwrap(env["OSSTUDIO_PB_B"]), password: pw)
    var wrong = false
    do { _ = try await Workshop.Client(server: server).login(email: env["OSSTUDIO_PB_A"]!, password: "falsch") } catch { wrong = true }
    XCTAssertTrue(wrong)
    let ca = Workshop.Client(server: server, token: a.token), cb = Workshop.Client(server: server, token: b.token)
    XCTAssertEqual(try await ca.refresh().id, a.id)
    var loanFields = Workshop.Loaner(device: "Leih-iPhone 13", borrowerName: "Test", dueAt: Date(timeIntervalSinceNow: -3 * 86400)).fields; loanFields["location"] = a.id
    let loan: Workshop.Loaner = try await ca.save(.loaners, id: "", fields: loanFields)
    XCTAssertTrue(loan.isOverdue())
    let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("Leihvertrag Test.pdf")
    try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdf)
    let withDoc: Workshop.Loaner = try await ca.attach(.loaners, id: loan.id, field: "document", file: pdf)
    XCTAssertEqual(withDoc.documents.count, 1)
    let downloaded = try await ca.download(collectionId: withDoc.collectionId, recordId: loan.id, fileName: withDoc.documents[0])
    XCTAssertEqual(downloaded, try Data(contentsOf: pdf))
    let noDoc: Workshop.Loaner = try await ca.detach(.loaners, id: loan.id, field: "document", fileName: withDoc.documents[0])
    XCTAssertTrue(noDoc.documents.isEmpty)
    var noteFields = Workshop.Note(title: "Fehler 4013", body: "Kabel tauschen", model: "iPhone 12", errorCode: "4013").fields; noteFields["location"] = a.id
    let note: Workshop.Note = try await ca.save(.notes, id: "", fields: noteFields)
    // Location B sees none of it and can't change it.
    let bLoans: [Workshop.Loaner] = try await cb.list(.loaners, sort: "-lent_at")
    let bNotes: [Workshop.Note] = try await cb.list(.notes, sort: "-updated")
    XCTAssertTrue(bLoans.isEmpty && bNotes.isEmpty)
    var blocked = false
    do { let _: Workshop.Loaner = try await cb.save(.loaners, id: loan.id, fields: ["device": "x"]) } catch { blocked = true }
    XCTAssertTrue(blocked)
    var foreign = false
    do { let _: Workshop.Loaner = try await cb.save(.loaners, id: "", fields: loanFields) } catch { foreign = true }
    XCTAssertTrue(foreign)
    try await ca.delete(.loaners, id: loan.id); try await ca.delete(.notes, id: note.id)
    let left: [Workshop.Loaner] = try await ca.list(.loaners, sort: "-lent_at")
    XCTAssertFalse(left.contains { $0.id == loan.id })
    try? FileManager.default.removeItem(at: pdf)
    print("Workshop live check passed against \(server.absoluteString)")
}
