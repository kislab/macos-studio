import AppKit
import SwiftUI
import StudioCore

/// "Beim Drucken aus FileMaker abbuchen": when FileMaker prints a repair order, read the current record
/// and take the replaced part (battery/display for that iPhone) out of stock – once per order.
@MainActor final class PrintBooking: ObservableObject {
    static let shared = PrintBooking()
    static let enabledKey = "workshopPrintBooking"
    private static let logKey = "workshopPrintBookings"
    private static let keysKey = "workshopPrintBookedKeys"

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var date = Date()
        var kind: Workshop.PartKind
        var model: String
        var order: String?
        var partId: String?
        var stockAfter: Int?
        /// Set when nothing could be booked (no matching part, empty, server error).
        var problem: String?
        var undone = false
        /// Entry on the server that makes sure the order is booked only once (any Mac, any receipt).
        var claimId: String?
        /// Not booked because this order was already booked earlier (here, on another Mac or from another receipt).
        var duplicate: Bool?
        var label: String { "\(kind == .battery ? String(localized: "Akku") : String(localized: "Display")) \(model)" }
    }

    @Published var enabled = UserDefaults.standard.object(forKey: PrintBooking.enabledKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey); restart() }
    }
    @Published private(set) var log: [Entry] = {
        guard let data = UserDefaults.standard.data(forKey: PrintBooking.logKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }()
    /// Last problem reading FileMaker (e.g. permission denied), shown on the Werkstatt page.
    @Published private(set) var lastError: String?
    /// What the last FileMaker print looked like to OS Studio (only kept in memory, for "Was wurde gelesen?").
    struct LastRead { var date = Date(); var fields: [(name: String, value: String)]; var summary: String }
    @Published private(set) var lastRead: LastRead?

    private var booked = Set(UserDefaults.standard.stringArray(forKey: PrintBooking.keysKey) ?? [])
    private var bookedOrder = UserDefaults.standard.stringArray(forKey: PrintBooking.keysKey) ?? []
    private var timer: Timer?
    private var knownJobs: Set<String>?
    private var fileMakerActiveAt: Date?
    private var observer: NSObjectProtocol?
    private let scriptQueue = DispatchQueue(label: "PrintBooking.applescript")
    /// FileMaker answered Apple events with -10004 (no "fmextscriptaccess"): read the screen instead.
    @Published private(set) var useScreen = UserDefaults.standard.bool(forKey: "workshopPrintBookingScreen") {
        didSet { UserDefaults.standard.set(useScreen, forKey: "workshopPrintBookingScreen") }
    }
    /// What FileMaker showed in the last seconds – its print window may already be closed when the job shows up.
    private var snapshots: [(date: Date, fields: [(name: String, value: String)])] = []
    private var snapshotting = false
    private var watcher: FileMakerWindowWatcher?
    /// "order → iPhone model", seen while FileMaker showed it (e.g. on the Artikel tab) – the print may not show it.
    private var knownModels = (UserDefaults.standard.dictionary(forKey: "workshopPrintBookingModels") as? [String: String] ?? [:])
        .filter { Workshop.RepairDetector.isPlausibleOrder($0.key) }

    private init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if Self.isFileMaker(app) { MainActor.assumeIsolated { PrintBooking.shared.fileMakerActiveAt = Date() } }
        }
    }

    /// Called at launch: polls the print queue every 2 s while switched on.
    func start() {
        restart()
        // On a shop Mac with FileMaker: ask right away for Accessibility, so reading the order works at the first print.
        if enabled, ProcessInfo.processInfo.environment["OSSTUDIO_WORKSHOP_EPHEMERAL"] != "1" {
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !FileMakerScreenReader.trusted, FileMakerScreenReader.fileMakerInstalled { FileMakerScreenReader.prompt() }
            }
        }
        // Test copies only: replay a printed order ("name␟value␞…") once the workshop data is loaded.
        if ProcessInfo.processInfo.environment["OSSTUDIO_WORKSHOP_EPHEMERAL"] == "1",
           let sample = ProcessInfo.processInfo.environment["OSSTUDIO_PRINT_SAMPLE"] {
            Task {
                for _ in 0..<40 where WorkshopStore.shared.parts.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                let fields = Workshop.RepairDetector.fields(fromScriptOutput: sample)
                let repair = Workshop.RepairDetector.analyze(fields)
                lastRead = LastRead(fields: fields, summary: Self.summary(repair, fieldCount: fields.count))
                if let repair { await book(repair) }
            }
        }
    }
    private func restart() {
        timer?.invalidate(); timer = nil; knownJobs = nil
        guard enabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { Task { await PrintBooking.shared.poll() } }
        }
    }

    nonisolated static func isFileMaker(_ app: NSRunningApplication?) -> Bool {
        app?.bundleIdentifier?.lowercased().hasPrefix("com.filemaker.client") == true
    }
    private var fileMaker: NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { Self.isFileMaker($0) }
    }

    private var polling = false
    private func poll() async {
        guard enabled, !polling, let app = fileMaker else { knownJobs = nil; return }
        polling = true; defer { polling = false }
        if FileMakerScreenReader.trusted {   // also before the first print, so the order is already known when FileMaker refuses scripts
            let pid = app.processIdentifier
            if watcher?.pid != pid {
                // A new FileMaker window (the print layout) is read at once, before the print script closes it again.
                watcher = FileMakerWindowWatcher(pid: pid) {
                    Task { @MainActor in
                        for delay in [300_000_000, 900_000_000, 1_600_000_000] as [UInt64] {
                            try? await Task.sleep(nanoseconds: delay)
                            await PrintBooking.shared.snapshot(pid: pid, force: true)
                        }
                    }
                }
            }
            if app.isActive { await snapshot(pid: pid, force: false) }
        } else {
            watcher = nil
        }
        let jobs = await Self.printJobs()
        guard let previous = knownJobs else { knownJobs = jobs; return }   // first look: only remember
        knownJobs = jobs
        let new = jobs.subtracting(previous)
        guard !new.isEmpty else { return }
        // Only prints made from FileMaker: it is in front, or was a moment ago (its print window just closed).
        let recent = fileMakerActiveAt.map { Date().timeIntervalSince($0) < 30 } ?? false
        guard app.isActive || recent else { return }
        await handlePrint(fileMakerID: app.bundleIdentifier ?? "com.filemaker.client.pro12", pid: app.processIdentifier)
    }

    /// Remembers what FileMaker shows now (kept 20 s).
    func snapshot(pid: pid_t, force: Bool) async {
        guard force || !snapshotting else { return }
        snapshotting = true; defer { snapshotting = false }
        let fields = Workshop.RepairDetector.fields(fromScreen: await FileMakerScreenReader.read(pid: pid))
        if !fields.isEmpty { snapshots.append((Date(), fields)) }
        let seen = Workshop.RepairDetector.orderAndModel(fields)
        if let order = seen.order, let model = seen.model, knownModels[order] != model {
            knownModels[order] = model
            if knownModels.count > 1000 { knownModels = Dictionary(uniqueKeysWithValues: Array(knownModels).suffix(800)) }
            UserDefaults.standard.set(knownModels, forKey: "workshopPrintBookingModels")
        }
        snapshots = Array(snapshots.filter { Date().timeIntervalSince($0.date) < 20 }.suffix(8))
    }

    /// Job ids of the print queue, including just-finished ones (`lpstat -W all -o`).
    nonisolated static func printJobs() async -> Set<String> {
        guard let result = try? await Command().run("/usr/bin/lpstat", ["-W", "all", "-o"], timeout: 10) else { return [] }
        return Set(result.output.split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) })
    }

    /// What OS Studio can read of the FileMaker order right now.
    private enum ReadOutcome {
        case read(fields: [(name: String, value: String)], repair: Workshop.Repair?)
        case failed(String)
    }

    private func readOrder(fileMakerID: String, pid: pid_t) async -> ReadOutcome {
        var fields: [(name: String, value: String)] = []
        if !useScreen {
            do {
                fields = Workshop.RepairDetector.fields(fromScriptOutput: try await readRecord(fileMakerID))
            } catch let error as NSError where error.code == -10004 || error.code == -10003 {
                useScreen = true   // FileMaker's own security blocks Apple events: from now on read the screen
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        guard useScreen else { return .read(fields: fields, repair: Workshop.RepairDetector.analyze(fields)) }
        guard FileMakerScreenReader.trusted else {
            return .failed(String(localized: "FileMaker erlaubt keine Abfrage per Skript. OS Studio braucht deshalb „Bedienungshilfen“, um den Auftrag vom Bildschirm zu lesen."))
        }
        // The order right now, else what FileMaker showed in the seconds before (print window already closed).
        let now = Workshop.RepairDetector.fields(fromScreen: await FileMakerScreenReader.read(pid: pid))
        let found = Workshop.RepairDetector.best([now] + snapshots.reversed().map(\.fields))
        var repair = found?.repair
        if repair?.model == nil, let order = repair?.order, let model = knownModels[order] { repair?.model = model }
        return .read(fields: found?.fields ?? now, repair: repair)
    }

    private func handlePrint(fileMakerID: String, pid: pid_t) async {
        let fields: [(name: String, value: String)], repair: Workshop.Repair?
        switch await readOrder(fileMakerID: fileMakerID, pid: pid) {
        case .failed(let message):
            lastError = message
            warnOnce(String(localized: "FileMaker-Auftrag nicht gelesen"), detail: FileMakerScreenReader.trusted || !useScreen ? message
                     : String(localized: "OS Studio fehlt die Freigabe „Bedienungshilfen“ – siehe Werkstatt-Seite."))
            return
        case .read(let f, let r): fields = f; repair = r
        }
        lastError = nil
        lastRead = LastRead(fields: fields, summary: Self.summary(repair, fieldCount: fields.count))
        guard let repair else { return }
        guard WorkshopStore.shared.connected else {
            let kinds = repair.kinds.map { $0 == .battery ? String(localized: "Akku") : String(localized: "Display") }.joined(separator: " + ")
            alert(title: "\(repair.model ?? "iPhone") \(kinds)", detail: String(localized: "nicht abgebucht – in der Werkstatt nicht angemeldet"), warning: true)
            return
        }
        await book(repair)
    }

    /// "Jetzt prüfen": reads the order open in FileMaker and says what a print would book – without printing or booking.
    struct CheckResult { var ok: Bool; var lines: [String] }
    @Published private(set) var checkResult: CheckResult?
    @Published private(set) var checking = false

    func checkNow() async {
        guard !checking else { return }
        checking = true; defer { checking = false }
        guard let app = fileMaker else {
            checkResult = CheckResult(ok: false, lines: [String(localized: "FileMaker läuft nicht. Öffne FileMaker und zeige einen Auftrag an.")]); return
        }
        switch await readOrder(fileMakerID: app.bundleIdentifier ?? "com.filemaker.client.pro12", pid: app.processIdentifier) {
        case .failed(let message):
            checkResult = CheckResult(ok: false, lines: [message])
        case .read(let fields, let repair):
            lastRead = LastRead(fields: fields, summary: Self.summary(repair, fieldCount: fields.count))
            guard let repair else {
                checkResult = CheckResult(ok: false, lines: [Self.summary(nil, fieldCount: fields.count),
                                                             String(localized: "Steht im Auftrag z. B. „Akkutausch“ oder „Display defekt“? Dann den Auftrag in FileMaker nach vorne holen und nochmal prüfen.")])
                return
            }
            var lines = [Self.summary(repair, fieldCount: fields.count)]
            var ok = repair.model != nil
            let store = WorkshopStore.shared
            if !store.connected {
                ok = false; lines.append(String(localized: "In der Werkstatt nicht angemeldet – es würde nichts abgebucht."))
            } else {
                await store.reload()
                for kind in repair.kinds {
                    let name = kind == .battery ? String(localized: "Akku") : String(localized: "Display")
                    let onServer = await serverBooking(repair, kind)
                    if bookedLocally(repair, kind) || onServer != nil {
                        lines.append(String(localized: "\(name): für diesen Auftrag schon abgebucht – wird nicht nochmal abgebucht."))
                    } else if let part = Workshop.RepairDetector.part(for: kind, model: repair.model, in: store.parts) {
                        if part.stock > 0 {
                            lines.append(String(localized: "\(name): würde 1 abbuchen (\(part.model), noch \(part.stock) auf Lager)."))
                        } else {
                            ok = false; lines.append(String(localized: "\(name): Bestand ist 0 – würde nicht abgebucht."))
                        }
                    } else {
                        ok = false
                        lines.append(repair.model == nil ? String(localized: "\(name): kein iPhone-Modell gefunden. Öffne im Auftrag kurz den Tab „Artikel“ und prüfe nochmal.")
                                                         : String(localized: "\(name): kein passendes Teil im Lager."))
                    }
                }
            }
            checkResult = CheckResult(ok: ok, lines: lines)
        }
    }

    /// Accessibility switched on but not working (e.g. old entry): remove OS Studio's entry and ask again.
    func resetAccessibility() async {
        let id = Bundle.main.bundleIdentifier ?? "com.appletools.macosstudio"
        _ = try? await Command().run("/usr/bin/tccutil", ["reset", "Accessibility", id], timeout: 10)
        FileMakerScreenReader.requestPermission()
    }

    /// A problem that would repeat at every print (missing permission …): shown at most every 10 minutes.
    private var lastWarning: Date?
    private func warnOnce(_ title: String, detail: String) {
        if let lastWarning, Date().timeIntervalSince(lastWarning) < 600 { return }
        lastWarning = Date()
        alert(title: title, detail: detail, warning: true)
    }

    static func summary(_ repair: Workshop.Repair?, fieldCount: Int) -> String {
        guard fieldCount > 0 else { return String(localized: "FileMaker hat keine Felder geliefert.") }
        guard let repair else { return String(localized: "\(fieldCount) Felder gelesen – kein Akku- oder Displaytausch erkannt.") }
        let kinds = repair.kinds.map { $0 == .battery ? String(localized: "Akku") : String(localized: "Display") }.joined(separator: " + ")
        return [String(localized: "Erkannt: \(kinds)"), repair.model ?? String(localized: "kein Modell"), repair.order.map { String(localized: "Auftrag \($0)") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    func book(_ repair: Workshop.Repair) async {
        let store = WorkshopStore.shared
        let pending = repair.kinds.filter { !bookedLocally(repair, $0) }
        guard !pending.isEmpty else { return }
        await store.reload()   // current stock of this location (another Mac may have changed it)
        for kind in pending {
            let key = "\(repair.key)|\(kind.rawValue)"
            var entry = Entry(kind: kind, model: repair.model ?? String(localized: "unbekanntes Modell"), order: repair.order)
            // Already booked for this order – on another Mac, or from the RMA when this is the Auszugsbeleg?
            if let earlier = await serverBooking(repair, kind) {
                remember(key)
                entry.duplicate = true
                entry.problem = earlier.created.map { String(localized: "nicht nochmal abgebucht – schon am \($0.formatted(date: .abbreviated, time: .shortened)) abgebucht") }
                    ?? String(localized: "nicht nochmal abgebucht – für diesen Auftrag schon abgebucht")
                if earlier.order != repair.order, !earlier.order.isEmpty { entry.order = earlier.order }
                add(entry); notify(entry)
                continue
            }
            if let part = Workshop.RepairDetector.part(for: kind, model: repair.model, in: store.parts) {
                entry.partId = part.id
                if part.stock <= 0 {
                    entry.problem = String(localized: "nicht abgebucht – Bestand ist 0")
                } else {
                    switch await claim(repair, kind, part: part) {
                    case .taken(let date):
                        remember(key)
                        entry.duplicate = true
                        entry.problem = date.map { String(localized: "nicht nochmal abgebucht – schon am \($0.formatted(date: .abbreviated, time: .shortened)) abgebucht") }
                            ?? String(localized: "nicht nochmal abgebucht – für diesen Auftrag schon abgebucht")
                        add(entry); notify(entry)
                        continue
                    case .claimed(let id): entry.claimId = id
                    case .unavailable: break   // older server or no order number: this Mac's own memory only
                    }
                    await store.adjust(part, by: -1)
                    entry.stockAfter = store.parts.first { $0.id == part.id }?.stock
                    if entry.stockAfter == part.stock {
                        entry.problem = String(localized: "nicht abgebucht – Server nicht erreichbar")
                        if let id = entry.claimId { await release(id); entry.claimId = nil }
                    }
                }
            } else {
                entry.problem = repair.model == nil ? String(localized: "nicht abgebucht – kein iPhone-Modell im Auftrag gefunden")
                                                    : String(localized: "nicht abgebucht – kein passendes Teil im Lager")
            }
            // Only a real booking counts as done: after "Bestand 0", "kein Teil" or a server error a reprint tries again.
            if entry.problem == nil { remember(key) }
            add(entry)
            notify(entry)
        }
    }

    /// This Mac already booked the order (under its own number or any other number on this receipt).
    private func bookedLocally(_ repair: Workshop.Repair, _ kind: Workshop.PartKind) -> Bool {
        booked.contains("\(repair.key)|\(kind.rawValue)") || repair.seenNumbers.contains { booked.contains("order:\($0)|\(kind.rawValue)") }
    }

    /// A booking on the server (any Mac of this location) for one of the numbers on this receipt.
    private func serverBooking(_ repair: Workshop.Repair, _ kind: Workshop.PartKind) async -> Workshop.PrintClaim? {
        guard let client = WorkshopStore.shared.client, let filter = Workshop.PrintClaim.filter(kind: kind, numbers: repair.seenNumbers) else { return nil }
        return try? await client.find(.printBookings, filter: filter, as: Workshop.PrintClaim.self).first
    }

    private enum Claim { case claimed(String), taken(Date?), unavailable }

    /// Reserves "order + part kind" on the server before taking the part. The server allows it only once per location,
    /// so two Macs printing the same order at the same moment can't both book.
    private func claim(_ repair: Workshop.Repair, _ kind: Workshop.PartKind, part: Workshop.Part) async -> Claim {
        let store = WorkshopStore.shared
        guard let client = store.client, let order = repair.order, !store.locationId.isEmpty else { return .unavailable }
        let numbers = repair.numbers.isEmpty ? Workshop.RepairDetector.digitRuns(order) : repair.numbers
        var fields: [String: Any] = ["order": order, "kind": kind.rawValue, "location": store.locationId, "part": part.id,
                                     "model": repair.model ?? "", "numbers": Workshop.PrintClaim.numbersField(numbers), "undone": false]
        do {
            let saved: Workshop.PrintClaim = try await client.save(.printBookings, id: "", fields: fields)
            return .claimed(saved.id)
        } catch Workshop.Failure.http(400, _) {
            // Exists already: booked (→ don't book again) or undone earlier (→ take it over again).
            guard !order.contains("'"), !order.contains("\\"),
                  let existing = try? await client.find(.printBookings, filter: "order='\(order)' && kind='\(kind.rawValue)'", as: Workshop.PrintClaim.self).first
            else { return .unavailable }
            guard existing.undone else { return .taken(existing.created) }
            fields["location"] = nil
            if let saved: Workshop.PrintClaim = try? await client.save(.printBookings, id: existing.id, fields: fields) { return .claimed(saved.id) }
            return .unavailable
        } catch {
            return .unavailable   // server without this collection yet, or offline
        }
    }

    /// Marks a server booking as undone, so printing the order again books it again.
    private func release(_ id: String) async {
        guard let client = WorkshopStore.shared.client else { return }
        _ = try? await client.save(.printBookings, id: id, fields: ["undone": true]) as Workshop.PrintClaim
    }

    func undo(_ entry: Entry) async {
        let store = WorkshopStore.shared
        guard !entry.undone, entry.problem == nil, let id = entry.partId, let part = store.parts.first(where: { $0.id == id }) else { return }
        await store.adjust(part, by: 1)
        if let claim = entry.claimId { await release(claim) }
        if let order = entry.order { forget("order:\(order)|\(entry.kind.rawValue)") }
        if let index = log.firstIndex(where: { $0.id == entry.id }) { log[index].undone = true; save() }
    }

    private func forget(_ key: String) {
        booked.remove(key); bookedOrder.removeAll { $0 == key }
        UserDefaults.standard.set(bookedOrder, forKey: Self.keysKey)
    }
    private func remember(_ key: String) {
        booked.insert(key); bookedOrder.append(key)
        if bookedOrder.count > 2000 { let drop = bookedOrder.prefix(bookedOrder.count - 2000); bookedOrder.removeFirst(drop.count); booked.subtract(drop) }
        UserDefaults.standard.set(bookedOrder, forKey: Self.keysKey)
    }
    private func add(_ entry: Entry) { log.insert(entry, at: 0); log = Array(log.prefix(50)); save() }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(log), forKey: Self.logKey) }

    /// Short notice over everything (also over FileMaker), e.g. "iPhone 13 Akku ausgebucht"; fades after a few seconds.
    private func notify(_ entry: Entry) {
        let part = entry.kind == .battery ? String(localized: "Akku") : String(localized: "Display")
        if entry.duplicate == true {
            alert(title: String(localized: "\(entry.model) \(part) – schon abgebucht"),
                  detail: [entry.order.map { String(localized: "Auftrag \($0)") }, entry.problem].compactMap { $0 }.joined(separator: " · "), warning: false)
        } else if let problem = entry.problem {
            alert(title: "\(entry.model) \(part)", detail: problem, warning: true)
        } else {
            alert(title: String(localized: "\(entry.model) \(part) ausgebucht"),
                  detail: [entry.order.map { String(localized: "Auftrag \($0)") }, entry.stockAfter.map { String(localized: "noch \($0) auf Lager") }]
                      .compactMap { $0 }.joined(separator: " · "),
                  warning: false)
        }
    }

    /// How a booking is shown: short overlay at the top of the screen, a Mac notification, or both.
    enum AlertStyle: String, CaseIterable, Identifiable {
        case overlay, mac, both
        var id: String { rawValue }
        var label: String {
            switch self {
            case .overlay: String(localized: "Oben einblenden")
            case .mac: String(localized: "Mac-Mitteilung")
            case .both: String(localized: "Beides")
            }
        }
    }
    @Published var alertStyle = AlertStyle(rawValue: UserDefaults.standard.string(forKey: "workshopPrintBookingAlert") ?? "") ?? .overlay {
        didSet { UserDefaults.standard.set(alertStyle.rawValue, forKey: "workshopPrintBookingAlert") }
    }

    func alert(title: String, detail: String, warning: Bool) {
        if alertStyle != .mac { BookingHUD.show(title: title, detail: detail, warning: warning) }
        if alertStyle != .overlay { Notifier.shared.postWorkshop(title: title, body: detail) }
    }

    /// "Testen": shows the example the way it is set up, books nothing.
    func testAlert() {
        alert(title: String(localized: "iPhone 13 Akku ausgebucht"), detail: String(localized: "Beispiel – es wurde nichts abgebucht"), warning: false)
    }

    /// All fields of FileMaker's current record as "name␟value␞…" via AppleScript (asks once for permission).
    private func readRecord(_ bundleID: String) async throws -> String {
        let source = """
        set sep to (ASCII character 31)
        set rs to (ASCII character 30)
        set out to ""
        tell application id "\(bundleID)"
            try
                set theNames to name of every cell of current record of window 1
                set theValues to cellValue of every cell of current record of window 1
            on error
                set theNames to name of every cell of current record of document 1
                set theValues to cellValue of every cell of current record of document 1
            end try
        end tell
        repeat with i from 1 to count of theValues
            set v to item i of theValues
            try
                set v to v as text
            on error
                set v to ""
            end try
            set n to ""
            try
                set n to item i of theNames as text
            end try
            set out to out & n & sep & v & rs
        end repeat
        return out
        """
        return try await withCheckedThrowingContinuation { continuation in
            scriptQueue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let text = result?.stringValue { continuation.resume(returning: text); return }
                let number = error?[NSAppleScript.errorNumber] as? Int ?? 0
                let message = number == -1743
                    ? String(localized: "OS Studio darf FileMaker nicht abfragen. Erlauben unter Systemeinstellungen → Datenschutz & Sicherheit → Automation → OS Studio → FileMaker.")
                    : String(localized: "FileMaker-Auftrag konnte nicht gelesen werden (\(number)).")
                continuation.resume(throwing: NSError(domain: "PrintBooking", code: number, userInfo: [NSLocalizedDescriptionKey: message]))
            }
        }
    }
}

/// Werkstatt page, parts tab: switch and the last bookings with Undo.
struct PrintBookingCard: View {
    @ObservedObject var booking = PrintBooking.shared
    @State private var showRead = false
    @State private var screenTrusted = FileMakerScreenReader.trusted
    @State private var fileMakerInstalled = FileMakerScreenReader.fileMakerInstalled
    @ObservedObject var store = WorkshopStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $booking.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Beim Drucken aus FileMaker abbuchen").font(.callout.weight(.semibold))
                    Text("Druckst du einen Auftrag mit „Akkutausch“ oder „Displaytausch“, nimmt OS Studio ein passendes Teil für das iPhone-Modell aus dem Lager – einmal pro Auftrag.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(.switch)
            HStack(spacing: 8) {
                Text("Meldung").font(.caption).foregroundStyle(.secondary)
                Picker("Meldung", selection: $booking.alertStyle) {
                    ForEach(PrintBooking.AlertStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("Testen") { booking.testAlert() }.controlSize(.small)
                Spacer()
            }
            if let read = booking.lastRead {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                    Text(verbatim: String(localized: "Letzter Druck \(read.date.formatted(date: .omitted, time: .shortened)): \(read.summary)"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Gelesene Felder …") { showRead = true }.buttonStyle(.link).font(.caption)
                        .popover(isPresented: $showRead) { ReadFieldsView(read: read) }
                }
            }
            if let error = booking.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            setup
            ForEach(booking.log.prefix(5)) { entry in
                HStack(spacing: 8) {
                    Image(systemName: entry.problem != nil ? "exclamationmark.circle" : entry.undone ? "arrow.uturn.backward.circle" : "printer")
                        .foregroundStyle(entry.problem != nil ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: entry.label).font(.callout.weight(.medium)).strikethrough(entry.undone)
                        Text(verbatim: [entry.date.formatted(date: .abbreviated, time: .shortened), entry.order.map { String(localized: "Auftrag \($0)") },
                                        entry.problem ?? (entry.undone ? String(localized: "rückgängig gemacht") : entry.stockAfter.map { String(localized: "noch \($0) auf Lager") })]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(entry.problem != nil ? Color.orange : Color.secondary)
                    }
                    Spacer()
                    if entry.problem == nil && !entry.undone {
                        Button("Rückgängig") { Task { await booking.undo(entry) } }.controlSize(.small)
                    }
                }
            }
        }
        .padding(12).card(radius: 12)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            screenTrusted = FileMakerScreenReader.trusted
            fileMakerInstalled = FileMakerScreenReader.fileMakerInstalled
        }
    }

    /// Einrichtung at a glance: FileMaker, permission, sign-in – and a check without printing.
    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Einrichtung").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            checkRow(fileMakerInstalled, String(localized: "FileMaker"),
                     fileMakerInstalled ? String(localized: "gefunden") : String(localized: "nicht gefunden – auf diesem Mac wird nichts abgebucht"))
            if fileMakerInstalled {
                HStack(spacing: 6) {
                    checkRow(screenTrusted, String(localized: "Bedienungshilfen"),
                             screenTrusted ? String(localized: "erlaubt – OS Studio kann den Auftrag lesen")
                                           : String(localized: "fehlt – ohne sie kann OS Studio den Auftrag nicht lesen"))
                    if !screenTrusted {
                        Button("Erlauben …") { FileMakerScreenReader.requestPermission() }.controlSize(.small)
                        Button("Hängt? Zurücksetzen …") { Task { await booking.resetAccessibility() } }.controlSize(.small)
                            .help("Wenn OS Studio in den Bedienungshilfen schon an ist, aber nicht wirkt: Eintrag zurücksetzen und neu fragen.")
                    }
                }
            }
            checkRow(store.connected, String(localized: "Werkstatt"),
                     store.connected ? String(localized: "angemeldet als \(Workshop.locationDisplayName(store.userName))") : String(localized: "nicht angemeldet – oben anmelden"))
            HStack(spacing: 8) {
                Button { Task { await booking.checkNow() } } label: {
                    Label("Jetzt prüfen", systemImage: "checkmark.seal")
                }.controlSize(.small).disabled(booking.checking || !fileMakerInstalled)
                Text("Liest den Auftrag, der in FileMaker offen ist, und zeigt, was beim Drucken abgebucht würde – ohne zu drucken.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            if let result = booking.checkResult {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(result.lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background((result.ok ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func checkRow(_ ok: Bool, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(ok ? Color.green : Color.orange)
            Text(verbatim: title).font(.caption.weight(.semibold))
            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Small floating panel at the top of the screen; doesn't take focus or clicks.
@MainActor enum BookingHUD {
    private static var panel: NSPanel?
    private static var hideTask: Task<Void, Never>?

    static func show(title: String, detail: String, warning: Bool, seconds: Double = 4) {
        let content = HUDView(title: title, detail: detail, warning: warning)
        let host = NSHostingView(rootView: content)
        host.frame.size = host.fittingSize
        let panel = Self.panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = .statusBar; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            Self.panel = p
            return p
        }()
        panel.contentView = host
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let frame = screen?.visibleFrame {
            panel.setFrame(NSRect(x: frame.midX - host.fittingSize.width / 2, y: frame.maxY - host.fittingSize.height - 24,
                                  width: host.fittingSize.width, height: host.fittingSize.height), display: true)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        if !warning { NSSound(named: "Glass")?.play() } else { NSSound(named: "Funk")?.play() }
        hideTask?.cancel()
        let shown = ProcessInfo.processInfo.environment["OSSTUDIO_HUD_SECONDS"].flatMap(Double.init) ?? seconds   // test copies
        hideTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(shown * 1_000_000_000))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; panel.animator().alphaValue = 0 }) { MainActor.assumeIsolated { panel.orderOut(nil) } }
        }
    }

    private struct HUDView: View {
        let title: String, detail: String, warning: Bool
        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 26)).foregroundStyle(warning ? Color.orange : Color.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 17, weight: .semibold)).fixedSize()
                    if !detail.isEmpty { Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).fixedSize() }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(minWidth: 280, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .padding(10)
        }
    }
}

/// The fields OS Studio read from FileMaker at the last print – to see why something was (not) recognized.
private struct ReadFieldsView: View {
    let read: PrintBooking.LastRead
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Gelesen beim letzten Druck").font(.headline)
            Text(verbatim: read.summary).font(.callout)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(Array(read.fields.enumerated()), id: \.offset) { _, field in
                        GridRow {
                            Text(verbatim: field.name.isEmpty ? "–" : field.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(verbatim: field.value).font(.caption).textSelection(.enabled).lineLimit(4)
                        }
                    }
                }
            }.frame(maxHeight: 360)
            Text("Nur auf diesem Mac, wird nicht gespeichert.").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(14).frame(width: 460)
    }
}
