import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers
import StudioCore

/// Sign-in token for the workshop database, kept in the login keychain (never the password).
enum WorkshopKeychain {
    private static let keychain = LoginTokenStore(service: "OS Studio Werkstatt-Anmeldung")
    /// Entry of versions up to 1.24.0, tied to one build: macOS asked for permission again after every update.
    private static let oldService = "OS Studio Werkstatt-Datenbank"
    private static let movedKey = "workshopTokenMoved"
    /// Test copies keep the token in memory only.
    private static let ephemeral = ProcessInfo.processInfo.environment["OSSTUDIO_WORKSHOP_EPHEMERAL"] == "1"
    nonisolated(unsafe) private static var memory: [String: String] = [:]

    static func token(for account: String) -> String? {
        // Test copies may start signed in (token from the local test server).
        if ephemeral { return memory[account] ?? ProcessInfo.processInfo.environment["OSSTUDIO_WORKSHOP_TOKEN"] }
        if let token = keychain.token(for: account) { return token }
        // Move the old entry once. macOS may ask one last time; after "Deny" the user just signs in again.
        guard !UserDefaults.standard.bool(forKey: movedKey) else { return nil }
        UserDefaults.standard.set(true, forKey: movedKey)
        var query = oldEntry(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let token = String(data: data, encoding: .utf8) else { return nil }
        if keychain.store(token, for: account) { SecItemDelete(oldEntry(account) as CFDictionary) }
        return token
    }
    static func store(_ token: String?, for account: String) {
        if ephemeral { memory[account] = token; return }
        SecItemDelete(oldEntry(account) as CFDictionary)
        if let token { keychain.store(token, for: account) } else { keychain.remove(account) }
    }
    private static func oldEntry(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: oldService, kSecAttrAccount as String: account]
    }
}

/// Connection to the workshop database and the loaded records.
@MainActor final class WorkshopStore: ObservableObject {
    static let shared = WorkshopStore()
    static let serverKey = "workshopServer"
    static let emailKey = "workshopEmail"

    @Published var serverText = UserDefaults.standard.string(forKey: WorkshopStore.serverKey).flatMap { $0.isEmpty ? nil : $0 } ?? Workshop.defaultServer
    @Published var email = UserDefaults.standard.string(forKey: WorkshopStore.emailKey) ?? ""
    @Published private(set) var client: Workshop.Client?
    /// Signed-in location ("Erlangen", "Nürnberg" …): every record belongs to one and each location only sees its own.
    @Published private(set) var userName = ""
    @Published private(set) var locationId = ""
    @Published private(set) var loaners: [Workshop.Loaner] = []
    @Published private(set) var notes: [Workshop.Note] = []
    @Published private(set) var rescues: [Workshop.Rescue] = []
    @Published private(set) var checks: [Workshop.Check] = []
    @Published private(set) var sticks: [Workshop.StickAccess] = []
    /// Computers started from a rescue stick that are reachable right now.
    @Published private(set) var machines: [Workshop.RescueMachine] = []
    /// The server has no rescue collections yet (its update has not been installed).
    @Published private(set) var rescueMissing = false
    @Published private(set) var loading = false
    @Published private(set) var loaded: Date?
    @Published var message: String?

    var connected: Bool { client?.token != nil }
    var overdueLoaners: [Workshop.Loaner] { loaners.filter { $0.isOverdue() } }
    private var account: String { "\(serverText.trimmingCharacters(in: .whitespaces))|\(Workshop.loginIdentity(email).lowercased())" }

    private init() {
        if let server = Workshop.serverURL(serverText), let token = WorkshopKeychain.token(for: account) {
            client = Workshop.Client(server: server, token: token)
            Task { await resume() }
        }
    }

    /// Start: renew the saved token, then load. A rejected token signs out.
    private func resume() async {
        guard let client else { return }
        do {
            let auth = try await client.refresh()
            signedIn(auth, server: client.server)
            await reload()
        } catch let failure as Workshop.Failure where failure.isUnauthorized {
            signOut(); message = String(localized: "Die Anmeldung ist abgelaufen. Bitte neu anmelden.")
        } catch {
            message = Self.describe(error)
        }
    }

    func connect(password: String) async {
        guard let server = Workshop.serverURL(serverText) else {
            message = String(localized: "Bitte eine Server-Adresse wie werkstatt.example.com oder http://192.168.1.10:8095 eingeben."); return
        }
        loading = true
        defer { loading = false }
        do {
            let auth = try await Workshop.Client(server: server).login(email: Workshop.loginIdentity(email), password: password)
            UserDefaults.standard.set(serverText.trimmingCharacters(in: .whitespaces), forKey: Self.serverKey)
            UserDefaults.standard.set(email.trimmingCharacters(in: .whitespaces), forKey: Self.emailKey)
            signedIn(auth, server: server)
            message = nil
        } catch {
            message = Self.describe(error)
            return
        }
        await reload()
    }
    private func signedIn(_ auth: Workshop.Account, server: URL) {
        client = Workshop.Client(server: server, token: auth.token)
        userName = auth.name
        locationId = auth.id
        WorkshopKeychain.store(auth.token, for: account)
    }
    func signOut() {
        WorkshopKeychain.store(nil, for: account)
        client = nil; userName = ""; locationId = ""; loaners = []; notes = []; rescues = []; checks = []; sticks = []; machines = []; loaded = nil
    }

    func reload() async {
        guard let client, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            async let l: [Workshop.Loaner] = client.list(.loaners, sort: "-lent_at")
            async let n: [Workshop.Note] = client.list(.notes, sort: "-updated")
            (loaners, notes) = try await (l, n)
            await loadRescues(client)
            loaded = Date()
            message = nil
        } catch {
            handle(error)
        }
    }

    /// Separate from the rest: a server without the rescue update must not break loaners and notes.
    private func loadRescues(_ client: Workshop.Client) async {
        do {
            async let r: [Workshop.Rescue] = client.list(.rescues, sort: "-created")
            async let s: [Workshop.StickAccess] = client.list(.rescueSticks, sort: "-created")
            (rescues, sticks) = try await (r, s)
            rescueMissing = false
            remindOfOldRescues()
            await loadChecks()
            await loadMachines()
        } catch Workshop.Failure.http(404, _) { rescueMissing = true } catch {}
    }
    /// A server without this table simply has no such reports.
    private func loadChecks() async {
        if let client, let found: [Workshop.Check] = try? await client.list(.checks, sort: "-created"), found != checks { checks = found }
    }
    func assign(_ check: Workshop.Check) async {
        await change { client in
            let saved: Workshop.Check = try await client.save(.checks, id: check.id, fields: ["location": locationId])
            if let i = checks.firstIndex(where: { $0.id == saved.id }) { checks[i] = saved }
        }
    }
    func delete(_ check: Workshop.Check) async {
        if check.isFree { await assign(check) }                  // only an own report can be deleted
        await change { client in try await client.delete(.checks, id: check.id); checks.removeAll { $0.id == check.id } }
    }
    // MARK: Old customer data
    @Published private var keepUntil = UserDefaults.standard.dictionary(forKey: "rescueKeepUntil") as? [String: Double] ?? [:]
    @Published var reminderDays = UserDefaults.standard.object(forKey: AppSettings.rescueReminderKey) as? Int ?? 30 {
        didSet { UserDefaults.standard.set(reminderDays, forKey: AppSettings.rescueReminderKey) }
    }
    /// Rescued data that is older than the chosen number of days. Nothing is ever deleted without a click.
    var outdatedRescues: [Workshop.Rescue] {
        let now = Date()
        return rescues.filter { $0.isOutdated(days: reminderDays, now: now) && (keepUntil[$0.id] ?? 0) < now.timeIntervalSince1970 }
    }
    func keep(_ list: [Workshop.Rescue], days: Int) {
        let known = Set(rescues.map(\.id)), end = Date().addingTimeInterval(Double(days) * 86_400).timeIntervalSince1970
        keepUntil = keepUntil.filter { known.contains($0.key) }.merging(list.map { ($0.id, end) }) { $1 }
        UserDefaults.standard.set(keepUntil, forKey: "rescueKeepUntil")
    }
    /// At most once a day, and only while OS Studio is not in front.
    private func remindOfOldRescues() {
        let count = outdatedRescues.count, today = Date().formatted(.iso8601.year().month().day()), key = "rescueReminderShown"
        guard count > 0, UserDefaults.standard.string(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)
        Notifier.shared.remind(String(localized: "Alte Kundendaten löschen?"), String(localized: "\(count) Rettungen sind älter als \(reminderDays) Tage."), id: "rescues")
    }

    /// Also while the tab is open, every few seconds. Without the server update there is simply no remote rescue.
    func loadMachines() async {
        guard let client, let found: [Workshop.RescueMachine] = try? await client.list(.rescueMachines, sort: "-updated") else { return }
        let online = found.filter { $0.isOnline() }
        if online != machines { machines = online }
    }
    /// Reports and rescue computers while the tab is open. The reports follow every few rounds, and at once when a rescue starts or ends.
    func watchRescues() async {
        var round = 0
        while !Task.isCancelled {
            let before = machines.map { "\($0.id) \($0.job?.key ?? "") \($0.job?.state ?? "") \($0.task?.name ?? "")" }
            await loadMachines()
            let changed = before != machines.map { "\($0.id) \($0.job?.key ?? "") \($0.job?.state ?? "") \($0.task?.name ?? "")" }
            if changed { round = -2 }
            round += 1
            if !rescueMissing, changed || round < 1 || round % 4 == 0 { await loadChecks() }
            if let client, !rescueMissing, changed || round < 1 || round % 4 == 0, let found: [Workshop.Rescue] = try? await client.list(.rescues, sort: "-created"), found != rescues { rescues = found }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
    }
    /// Takes a free rescue computer for the signed-in location, or gives it back to all. The server allows nothing else.
    func assign(_ machine: Workshop.RescueMachine, taking: Bool) async -> String? {
        guard let client else { return String(localized: "Bitte zuerst anmelden.") }
        do {
            let saved: Workshop.RescueMachine = try await client.save(.rescueMachines, id: machine.id, fields: ["location": taking ? locationId : ""])
            if let i = machines.firstIndex(where: { $0.id == saved.id }) { machines[i] = saved }
            return nil
        } catch Workshop.Failure.http(404, _) {
            await loadMachines()
            return taking ? String(localized: "Der Rettungs-Rechner wurde gerade einem anderen Standort zugeordnet oder neu gestartet.") : String(localized: "Der Rettungs-Rechner ist nicht mehr zugeordnet.")
        } catch { return Self.describe(error) }
    }
    /// Sends an order to a rescue computer and waits for its answer. Returns nil on success, otherwise what went wrong.
    func order(_ action: String, _ data: [String: Any] = [:], to machine: Workshop.RescueMachine) async -> String? { await ask(action, data, of: machine).problem }
    private func ask(_ action: String, _ data: [String: Any], of machine: Workshop.RescueMachine, wait: Double = 45) async -> (problem: String?, answer: String) {
        guard let client else { return (String(localized: "Bitte zuerst anmelden."), "") }
        do {
            var command: Workshop.RescueCommand = try await client.save(.rescueCommands, id: "", fields: ["location": locationId, "stick": machine.stick, "session": machine.session, "action": action, "data": data, "state": "new"])
            let end = Date().addingTimeInterval(wait)
            while command.state == "new", Date() < end {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let now: Workshop.RescueCommand = try? await client.find(.rescueCommands, filter: "id='\(command.id)'").first { command = now }
            }
            // Withdrawn or finished: an order never stays behind and starts something later.
            try? await client.delete(.rescueCommands, id: command.id)
            await loadMachines()
            if command.state == "new" { return (String(localized: "Der Rettungs-Rechner hat nicht geantwortet. Ist er noch an und mit dem Internet verbunden?"), "") }
            return command.state == "done" ? (nil, command.answer) : (command.answer, "")
        } catch { return (Self.describe(error), "") }
    }
    /// Takes a report nobody has claimed for the signed-in location. The server allows nothing else.
    func assign(_ rescue: Workshop.Rescue) async {
        await change { client in
            let saved: Workshop.Rescue = try await client.save(.rescues, id: rescue.id, fields: ["location": locationId])
            if let i = rescues.firstIndex(where: { $0.id == saved.id }) { rescues[i] = saved }
        }
    }
    func delete(_ rescue: Workshop.Rescue) async {
        if rescue.isFree { await assign(rescue) }                // only an own report can be deleted
        await change { client in try await client.delete(.rescues, id: rescue.id); rescues.removeAll { $0.id == rescue.id } }
    }
    /// Where the rescued data of a report can be reached right now.
    enum Place { case mac(URL), remote(Workshop.RescueMachine), away }
    func place(of rescue: Workshop.Rescue) -> Place {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        if let folder = rescue.location(volumes: volumes) { return .mac(folder) }
        if let machine = machines.first(where: { !$0.isFree && $0.job?.running != true && $0.targets.contains { $0.name == rescue.target } }) { return .remote(machine) }
        return .away
    }
    /// Deletes reports and, where reachable, the rescued data. A report stays if its data could not be deleted. Returns what went wrong.
    func delete(_ list: [Workshop.Rescue], data: Bool) async -> String? {
        var problems: [String] = [], reports: [Workshop.Rescue] = [], remote: [String: (machine: Workshop.RescueMachine, target: String, list: [Workshop.Rescue])] = [:]
        for rescue in list {
            guard data else { reports.append(rescue); continue }
            switch place(of: rescue) {
            case .away: reports.append(rescue)
            case .remote(let machine): remote[machine.id + rescue.target, default: (machine, rescue.target, [])].list.append(rescue)
            case .mac(let folder):
                do {
                    try await Self.closeImage(in: folder)
                    try await Task.detached { try rescue.deleteData(at: folder) }.value
                    reports.append(rescue)
                } catch { problems.append("\(rescue.title): \(error.localizedDescription)") }
            }
        }
        for group in remote.values {
            for start in stride(from: 0, to: group.list.count, by: 10) {
                let part = Array(group.list[start..<min(start + 10, group.list.count)])
                let (problem, answer) = await ask("delete", ["target": group.target, "keys": part.map(\.key)], of: group.machine, wait: 120)
                if let problem { problems.append(problem); continue }
                let gone = Set(answer.split(separator: " ").map(String.init))
                reports += part.filter { gone.contains($0.key) }
                let missing = part.filter { !gone.contains($0.key) }
                if !missing.isEmpty { problems.append(String(localized: "Nicht auf der Festplatte am Rettungs-Rechner gefunden: \(missing.map(\.title).joined(separator: ", ")). Den Bericht kannst du ohne die Daten löschen.")) }
            }
        }
        for rescue in reports { await delete(rescue) }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }
    /// A disk image that is still open in Finder is ejected before its file goes.
    private static func closeImage(in folder: URL) async throws {
        let info = try await Command().run("/usr/bin/hdiutil", ["info", "-plist"], timeout: 30)
        let list = (try? PropertyListSerialization.propertyList(from: Data(info.output.utf8), format: nil)) as? [String: Any]
        for image in list?["images"] as? [[String: Any]] ?? [] where (image["image-path"] as? String).map({ URL(fileURLWithPath: $0).standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path }) == true {
            guard let device = (image["system-entities"] as? [[String: Any]])?.compactMap({ $0["dev-entry"] as? String }).min(by: { $0.count < $1.count }) else { continue }
            let result = try await Command().run("/usr/bin/hdiutil", ["detach", device], timeout: 60)
            if result.status != 0 { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: String(localized: "Das Abbild ist noch geöffnet. Bitte im Finder auswerfen und noch einmal versuchen.")]) }
        }
    }
    func lock(_ stick: Workshop.StickAccess) async {
        await change { client in try await client.delete(.rescueSticks, id: stick.id); sticks.removeAll { $0.id == stick.id } }
    }
    /// Login for a new stick; the returned file goes onto it.
    func createStickAccess(label: String) async throws -> (id: String, file: Data) {
        guard let client else { throw Workshop.Failure.invalidResponse }
        let access = RescueStick.Access.random()
        let saved: Workshop.StickAccess = try await client.save(.rescueSticks, id: "", fields: access.fields(location: locationId, label: label))
        return (saved.id, try access.file(server: client.server, location: userName))
    }
    func discardStickAccess(_ id: String) async { try? await client?.delete(.rescueSticks, id: id) }

    /// Opens an encrypted disk on a rescue computer. The password leaves this Mac only encrypted.
    func unlock(_ disk: Workshop.RescueMachine.Disk, password: String, on machine: Workshop.RescueMachine) async -> String? {
        guard let data = try? machine.unlockOrder(disk, password: password) else { return String(localized: "Diese Version des Sticks kann keine Festplatten entsperren. Bitte den Stick neu erstellen.") }
        return await ask("unlock", data, of: machine, wait: 90).problem
    }

    /// Runs one change, then shows the server's answer; a rejected token signs out.
    private func change(_ work: (Workshop.Client) async throws -> Void) async {
        guard let client else { return }
        do { try await work(client) } catch { handle(error) }
    }
    private func handle(_ error: Error) {
        if let failure = error as? Workshop.Failure, failure.isUnauthorized {
            signOut(); message = String(localized: "Die Anmeldung ist abgelaufen. Bitte neu anmelden.")
        } else {
            message = Self.describe(error)
        }
    }
    static func describe(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return String(localized: "Server nicht erreichbar. Stimmt die Adresse, und ist der Mac online?")
            default: break
            }
        }
        if let failure = error as? Workshop.Failure, case .http(400, let text) = failure, text?.contains("authenticate") == true {
            return String(localized: "Benutzer oder Passwort stimmt nicht.")
        }
        return error.localizedDescription
    }

    /// New records get this Mac's location; existing ones keep theirs.
    private func owned(_ fields: [String: Any], new: Bool) -> [String: Any] {
        var f = fields
        if new { f["location"] = locationId }
        return f
    }

    @discardableResult
    func save(_ loaner: Workshop.Loaner) async -> Workshop.Loaner? {
        var result: Workshop.Loaner?
        await change { client in
            let saved: Workshop.Loaner = try await client.save(.loaners, id: loaner.id, fields: owned(loaner.fields, new: loaner.id.isEmpty))
            if let index = loaners.firstIndex(where: { $0.id == saved.id }) { loaners[index] = saved } else { loaners.insert(saved, at: 0) }
            result = saved
        }
        return result
    }
    /// Saves the loan and then builds, attaches and opens the loan agreement for printing – one step when lending a device.
    func saveAndContract(_ loaner: Workshop.Loaner) async {
        guard let saved = await save(loaner) else { return }
        await makeContract(saved)
    }
    func markReturned(_ loaner: Workshop.Loaner, _ returned: Bool) async {
        var copy = loaner
        copy.returnedAt = returned ? Date() : nil
        await save(copy)
    }
    func delete(_ loaner: Workshop.Loaner) async {
        await change { client in try await client.delete(.loaners, id: loaner.id); loaners.removeAll { $0.id == loaner.id } }
    }
    func attach(_ files: [URL], to loaner: Workshop.Loaner) async {
        await change { client in
            for file in files {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                let saved: Workshop.Loaner = try await client.attach(.loaners, id: loaner.id, field: "document", file: file)
                if let index = loaners.firstIndex(where: { $0.id == saved.id }) { loaners[index] = saved }
            }
        }
    }
    /// Builds the loan agreement PDF from the loaner's data, attaches a copy to the record and opens it for printing.
    func makeContract(_ loaner: Workshop.Loaner) async {
        guard let url = DeviceReport.loanerContract(loaner, shop: userName) else { return }
        await attach([url], to: loaner)
        NSWorkspace.shared.open(url)
    }
    func detach(_ fileName: String, from loaner: Workshop.Loaner) async {
        await change { client in
            let saved: Workshop.Loaner = try await client.detach(.loaners, id: loaner.id, field: "document", fileName: fileName)
            if let index = loaners.firstIndex(where: { $0.id == saved.id }) { loaners[index] = saved }
        }
    }
    /// Downloads a document into a temporary folder and opens it (Preview for PDFs and photos).
    func open(_ fileName: String, of loaner: Workshop.Loaner) async {
        await change { client in
            let data = try await client.download(collectionId: loaner.collectionId.isEmpty ? Workshop.Collection.loaners.rawValue : loaner.collectionId,
                                                 recordId: loaner.id, fileName: fileName)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Werkstatt-\(loaner.id)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent((fileName as NSString).lastPathComponent)
            try data.write(to: file, options: .atomic)
            NSWorkspace.shared.open(file)
        }
    }

    // Notes
    func save(_ note: Workshop.Note) async {
        var copy = note
        if copy.author.isEmpty { copy.author = userName }
        await change { client in
            let saved: Workshop.Note = try await client.save(.notes, id: copy.id, fields: owned(copy.fields, new: copy.id.isEmpty))
            notes.removeAll { $0.id == saved.id }
            notes.insert(saved, at: 0)
        }
    }
    func delete(_ note: Workshop.Note) async {
        await change { client in try await client.delete(.notes, id: note.id); notes.removeAll { $0.id == note.id } }
    }
}

/// "Werkstatt": loaner devices with documents and team notes from the workshop server.
struct WorkshopView: View {
    @ObservedObject var store = WorkshopStore.shared
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var studio: StudioModel
    @ObservedObject var photos: DevicePhotoStore
    @State private var creatingStick = false
    @State private var tab = 0
    @State private var password = ""
    @State private var showServer = WorkshopStore.shared.serverText.trimmingCharacters(in: .whitespaces) != Workshop.defaultServer
    @State private var query = ""
    @State private var loanerFilter = 0
    @State private var editLoaner: Workshop.Loaner?
    @State private var editNote: Workshop.Note?
    @State private var confirmDelete: (() -> Void)?
    @State private var deleteTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PageHeader(title: String(localized: "Werkstatt"),
                           subtitle: String(localized: "Leihgeräte, Team-Notizen und Datenrettungen deines Standorts – auf allen Macs dort gleich."))
                Spacer()
                if store.connected {
                    if store.loading { ProgressView().controlSize(.small).padding(.top, 8) }
                    Button { Task { await store.reload() } } label: { Image(systemName: "arrow.clockwise") }
                        .help("Neu laden").disabled(store.loading)
                    Menu {
                        Text("Standort: \(store.userName)")
                        Text(verbatim: store.client?.server.absoluteString ?? "")
                        Divider()
                        Button("Abmelden") { store.signOut() }
                    } label: { Label(store.userName.isEmpty ? String(localized: "Verbunden") : store.userName, systemImage: "mappin.circle.fill") }
                        .fixedSize()
                }
            }
            if let message = store.message {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading).card(radius: 10, tint: .orange)
            }
            if store.connected { content } else {
                connectCard
                Text("Ohne Anmeldung").font(.headline).padding(.top, 6)
                RescueCard(studio: studio)
                Spacer()
            }
        }
        .task(id: store.connected) {
            // Fresh numbers while the page is open (other Macs change them too).
            while store.connected, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { await store.reload() }
            }
        }
        .sheet(isPresented: $creatingStick) { RescueStickSheet(studio: studio, store: store) }
        .sheet(item: $editLoaner) { loaner in
            LoanerEditor(loaner: loaner, photos: photos) { saved, printContract in
                Task { if printContract { await store.saveAndContract(saved) } else { await store.save(saved) } }
            }
        }
        .sheet(item: $editNote) { note in NoteEditor(note: note, model: currentModel ?? "") { saved in Task { await store.save(saved) } } }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Löschen", role: .destructive) { confirmDelete?(); confirmDelete = nil }
        } message: { Text("Das lässt sich nicht rückgängig machen und gilt für alle Macs.") }
    }

    private var currentModel: String? {
        monitor.devices.first { $0.productType.hasPrefix("iPhone") }?.modelName
    }

    // MARK: Connect

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(String(localized: "Mit dem Werkstatt-Server verbinden"), symbol: "server.rack")
            Text("Jeder Standort hat ein eigenes Konto und sieht nur seine eigenen Leihgeräte und Notizen. Melde dich einmal pro Mac mit dem Benutzer deines Standorts an – das Passwort wird nicht gespeichert, nur die Anmeldung im Schlüsselbund.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                if showServer {
                    GridRow {
                        Text("Server")
                        TextField(text: $store.serverText, prompt: Text(verbatim: Workshop.defaultServer)) { Text("Server") }
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 340)
                    }
                }
                GridRow {
                    Text("Benutzer")
                    TextField(text: $store.email, prompt: Text("z. B. Erlangen")) { Text("Benutzer") }
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 340).textContentType(.username)
                }
                GridRow {
                    Text("Passwort")
                    SecureField("Passwort", text: $password).textFieldStyle(.roundedBorder).frame(maxWidth: 340)
                        .onSubmit(connect)
                }
            }
            HStack {
                Button("Verbinden", action: connect).buttonStyle(.borderedProminent)
                    .disabled(store.loading || store.serverText.trimmingCharacters(in: .whitespaces).isEmpty || store.email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                if store.loading { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 6) {
                Text("Benutzer ist der Standort, z. B. Erlangen oder Nürnberg.")
                Spacer()
                Button(showServer ? "Standard-Server verwenden" : "Anderer Server …") {
                    if showServer { store.serverText = Workshop.defaultServer }
                    showServer.toggle()
                }.buttonStyle(.link)
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(16).frame(maxWidth: 620, alignment: .leading).card()
    }
    private func connect() {
        let entered = password
        Task {
            await store.connect(password: entered)
            if store.connected { password = "" }
        }
    }

    // MARK: Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                FilterChips(options: [String(localized: "Leihgeräte"), String(localized: "Team-Notizen"), String(localized: "Datenrettung"), String(localized: "Software-Probleme")], selection: $tab)
                Spacer()
                // "Datenrettung" and "Software-Probleme" have their own actions.
                if tab != 2 && tab != 3 {
                    Button {
                        if tab == 0 { editLoaner = Workshop.Loaner() } else { editNote = Workshop.Note(model: currentModel ?? "") }
                    } label: { Label(tab == 0 ? "Leihgerät verleihen" : "Notiz schreiben", systemImage: "plus") }.buttonStyle(.borderedProminent)
                }
            }
            if tab == 3 {
                experimentalBanner
                SoftwareCheckView()
            } else {
                SearchField(prompt: tab == 2 ? String(localized: "Auftrag, Festplatte oder Rechner suchen") : String(localized: "Modell, Name, Seriennummer oder Fehlercode suchen"), text: $query)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if tab == 2 { experimentalBanner; rescueIntelHint }
                        if tab == 0 { loanerList } else if tab == 2 { RescueList(store: store, studio: studio, query: query) { creatingStick = true } } else { notesList }
                        if tab != 2 { RemoteStatusCard().padding(.top, 6) }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Shown on the still-new, not-yet-hardware-tested tabs (Datenrettung, Software-Probleme).
    private var experimentalBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "flask.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Experimentell").font(.callout.weight(.semibold))
                Text("Neu und noch nicht an echter Hardware getestet. Bitte mit Bedacht einsetzen.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.3)))
    }

    /// Shown only on the Datenrettung tab: the Revive stick is x86_64, so it boots Intel Macs and PCs, not Apple-chip Macs.
    private var rescueIntelHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu").foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Erstmal nur für Intel-Macs").font(.callout.weight(.semibold))
                Text("Der Rettungs-Stick startet Intel-Macs und PCs. Macs mit Apple-Chip (M1/M2/M3/M4) lassen sich damit nicht starten.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.blue.opacity(0.3)))
    }

    // MARK: Loaners

    @ViewBuilder private var loanerList: some View {
        HStack {
            Picker("Anzeigen", selection: $loanerFilter) {
                Text("Verliehen").tag(0); Text("Zurück").tag(1); Text("Alle").tag(2)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            if !store.overdueLoaners.isEmpty {
                Label("\(store.overdueLoaners.count) überfällig", systemImage: "clock.badge.exclamationmark").foregroundStyle(.red).font(.callout.weight(.semibold))
            }
        }
        let shown = store.loaners.filter { loaner in
            (loanerFilter == 2 || (loanerFilter == 0) == loaner.isOpen)
                && (query.isEmpty || [loaner.device, loaner.serial, loaner.borrowerName, loaner.borrowerPhone, loaner.note].contains { $0.localizedCaseInsensitiveContains(query) })
        }
        if shown.isEmpty {
            empty(store.loaners.isEmpty ? String(localized: "Noch keine Leihgeräte. Trag eins mit „Leihgerät verleihen“ ein.") : String(localized: "Nichts gefunden."))
        }
        ForEach(shown) { loaner in loanerRow(loaner) }
    }
    private func loanerRow(_ loaner: Workshop.Loaner) -> some View {
        let overdue = loaner.isOverdue()
        let status: (text: LocalizedStringKey, color: Color) =
            !loaner.isOpen ? ("zurück", .green) : overdue ? ("überfällig", .red) : ("verliehen", .accentColor)
        // The loan agreement OS Studio generated carries "Leihvertrag" in its file name; keep it apart from other scans/photos.
        let contractDoc = loaner.documents.first { $0.localizedCaseInsensitiveContains("Leihvertrag") }
        let otherDocs = loaner.documents.filter { $0 != contractDoc }
        return HStack(spacing: 14) {
            // Framed photo tile on white, so the device stands out. Fallback: a device glyph.
            ZStack {
                if let image = modelPhoto(loaner.device) {
                    Color.white
                    Image(nsImage: image).resizable().scaledToFit().padding(8)
                } else {
                    LinearGradient(colors: [status.color.opacity(0.18), status.color.opacity(0.05)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: Self.deviceGlyph(loaner.device)).font(.system(size: 40, weight: .light)).foregroundStyle(status.color)
                }
            }
            .frame(width: 104, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor).opacity(0.6)))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(loaner.device.isEmpty ? String(localized: "Leihgerät") : loaner.device)
                        .font(.title3.weight(.semibold))
                    Text(status.text).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 4).background(status.color, in: Capsule())
                    Spacer(minLength: 4)
                    LoanerInfoButton(loaner: loaner)
                    Menu {
                        Button("Bearbeiten …") { editLoaner = loaner }
                        Button("Dokument hinzufügen …") { pickDocuments(for: loaner) }
                        Button("Löschen …", role: .destructive) { ask(String(localized: "Leihe „\(loaner.device)“ löschen?")) { Task { await store.delete(loaner) } } }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
                if !loaner.borrowerName.isEmpty || !loaner.borrowerPhone.isEmpty {
                    Text(verbatim: [loaner.borrowerName, loaner.borrowerPhone].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    if let lent = loaner.lentAt { fact("seit", lent.formatted(date: .abbreviated, time: .omitted)) }
                    if !loaner.serviceNumber.isEmpty { fact("Service", loaner.serviceNumber) }
                    if !loaner.serial.isEmpty { fact("Serie", loaner.serial) }
                    if let returned = loaner.returnedAt {
                        fact("zurück", returned.formatted(date: .abbreviated, time: .omitted), .green)
                    } else if let due = loaner.dueAt {
                        fact(overdue ? "überfällig" : "bis", due.formatted(date: .abbreviated, time: .omitted), overdue ? .red : nil)
                    }
                }
                HStack(spacing: 10) {
                    Button { Task { await store.markReturned(loaner, loaner.isOpen) } } label: {
                        Label(loaner.isOpen ? "Zurückgegeben" : "Wieder verliehen", systemImage: "arrow.uturn.left")
                    }.buttonStyle(.borderedProminent)
                    // Smart contract button: a loan agreement already exists → print it; none yet → create it.
                    if let contract = contractDoc {
                        Menu {
                            Button("Drucken …") { Task { await store.open(contract, of: loaner) } }
                            Button("Neu erstellen …") { Task { await store.makeContract(loaner) } }
                            Button("Entfernen …", role: .destructive) { ask(String(localized: "Dokument entfernen?")) { Task { await store.detach(contract, from: loaner) } } }
                        } label: { Label("Vertrag drucken", systemImage: "printer") } primaryAction: { Task { await store.open(contract, of: loaner) } }
                            .menuStyle(.borderedButton).fixedSize()
                    } else {
                        Button { Task { await store.makeContract(loaner) } } label: { Label("Leihvertrag", systemImage: "doc.badge.plus") }
                            .help(Text(verbatim: "Erstellt den Leihvertrag aus den Daten – zum Ausdrucken und Unterschreiben – und hängt ihn an die Leihe an"))
                    }
                    // Other attached documents (signed agreement, handover record, photos …).
                    ForEach(otherDocs, id: \.self) { name in
                        Menu {
                            Button("Öffnen") { Task { await store.open(name, of: loaner) } }
                            Button("Entfernen …", role: .destructive) { ask(String(localized: "Dokument entfernen?")) { Task { await store.detach(name, from: loaner) } } }
                        } label: { Label(Self.displayName(name), systemImage: "doc.text") } primaryAction: { Task { await store.open(name, of: loaner) } }
                            .menuStyle(.borderedButton).fixedSize()
                    }
                    Button { pickDocuments(for: loaner) } label: { Label(loaner.documents.isEmpty ? "Vertrag/Foto …" : "Dokument …", systemImage: "paperclip") }
                        .help("PDF oder Foto, z. B. den unterschriebenen Leihvertrag oder das Übergabeprotokoll")
                    if !loaner.note.isEmpty { Text(loaner.note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .controlSize(.large)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(overdue ? Color.red.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.5)))
    }

    /// The official model photo for a loaner's free-text device name ("iPhone XR (weiß)" → Apple's iPhone XR photo;
    /// "iPhone SE" → the newest cached SE generation).
    private func modelPhoto(_ device: String) -> NSImage? { photos.bestImage(for: device) }

    static func deviceGlyph(_ device: String) -> String {
        let d = device.lowercased()
        if d.contains("ipad") { return "ipad" }
        if d.contains("imac") { return "desktopcomputer" }
        if d.contains("macbook") || d.contains("mac mini") || d.contains("mac studio") || d.contains("mac ") { return "laptopcomputer" }
        if d.contains("watch") { return "applewatch" }
        if d.contains("airpod") { return "airpodspro" }
        return "iphone"
    }

    /// A small labelled fact chip for the loaner row (service number, serial, due date).
    private func fact(_ label: LocalizedStringKey, _ value: String, _ valueColor: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: value).fontWeight(.medium).foregroundStyle(valueColor ?? .primary)
        }
        .font(.caption)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor).opacity(0.5)))
    }
    /// "vertrag_ab12cd34ef.pdf" → "vertrag.pdf" (PocketBase adds a random suffix).
    static func displayName(_ stored: String) -> String {
        let ext = (stored as NSString).pathExtension
        var base = (stored as NSString).deletingPathExtension
        if let range = base.range(of: #"_[a-z0-9]{10}$"#, options: .regularExpression) { base.removeSubrange(range) }
        return ext.isEmpty ? base : "\(base).\(ext)"
    }
    private func pickDocuments(for loaner: Workshop.Loaner) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf, .jpeg, .png, .heic]
        panel.message = String(localized: "Leihvertrag oder Übergabeprotokoll wählen (PDF oder Foto, bis 20 MB)")
        guard panel.runModal() == .OK else { return }
        let files = panel.urls
        Task { await store.attach(files, to: loaner) }
    }

    // MARK: Notes

    @ViewBuilder private var notesList: some View {
        let model = currentModel
        let shown = store.notes.filter { $0.matches(query) }
            .sorted { a, b in
                // Notes for the connected iPhone first.
                let am = model.map { Workshop.sameModel(a.model, $0) } ?? false
                let bm = model.map { Workshop.sameModel(b.model, $0) } ?? false
                return am && !bm
            }
        if shown.isEmpty {
            empty(store.notes.isEmpty ? String(localized: "Noch keine Notizen. Halte fest, was bei welchem Modell oder Fehlercode geholfen hat.") : String(localized: "Nichts gefunden."))
        }
        ForEach(shown) { note in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(note.title.isEmpty ? String(localized: "Ohne Titel") : note.title).font(.headline)
                    if !note.model.isEmpty { tag(note.model, .accentColor) }
                    if !note.errorCode.isEmpty { tag(String(localized: "Fehler \(note.errorCode)"), .red) }
                    Spacer()
                    Menu {
                        Button("Bearbeiten …") { editNote = note }
                        Button("Löschen …", role: .destructive) { ask(String(localized: "Notiz löschen?")) { Task { await store.delete(note) } } }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
                if !note.body.isEmpty { Text(note.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                Text(verbatim: [note.author, note.updated?.formatted(date: .abbreviated, time: .shortened) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).card(radius: 12)
            .contentShape(Rectangle()).onTapGesture(count: 2) { editNote = note }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.12), in: Capsule())
    }
    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).padding(20).frame(maxWidth: .infinity)
    }
    private func ask(_ title: String, _ action: @escaping () -> Void) {
        deleteTitle = title; confirmDelete = action
    }
}

// MARK: Editors

struct LoanerEditor: View {
    @State var loaner: Workshop.Loaner
    var photos: DevicePhotoStore
    /// Second argument: also build and open the loan agreement for printing right after saving (new loans).
    let save: (Workshop.Loaner, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    private var isNew: Bool { loaner.id.isEmpty }
    /// A loan agreement OS Studio made is already attached (its file name carries "Leihvertrag").
    private var hasContract: Bool { loaner.documents.contains { $0.localizedCaseInsensitiveContains("Leihvertrag") } }

    /// Name, phone and serial are required (plus the device), so a loan can always be identified and the borrower reached.
    private var valid: Bool {
        [loaner.device, loaner.serial, loaner.borrowerName, loaner.borrowerPhone].allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    private func filled(_ s: String) -> Bool { !s.trimmingCharacters(in: .whitespaces).isEmpty }
    private var lentBase: Date { loaner.lentAt ?? Date() }
    private func setDue(_ days: Int?) { loaner.dueAt = days.map { Calendar.current.date(byAdding: .day, value: $0, to: lentBase)! } }
    private func dueIs(_ days: Int?) -> Bool {
        guard let days else { return loaner.dueAt == nil }
        guard let due = loaner.dueAt, let target = Calendar.current.date(byAdding: .day, value: days, to: lentBase) else { return false }
        return Calendar.current.isDate(due, inSameDayAs: target)
    }
    private func headerPhoto() -> NSImage? {
        loaner.device.trimmingCharacters(in: .whitespaces).isEmpty ? nil : photos.bestImage(for: loaner.device)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Kopf mit Live-Foto des Geräts
            HStack(spacing: 14) {
                ZStack {
                    if let img = headerPhoto() { Color.white; Image(nsImage: img).resizable().scaledToFit().padding(6) }
                    else { LinearGradient(colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.05)], startPoint: .top, endPoint: .bottom)
                           Image(systemName: WorkshopView.deviceGlyph(loaner.device)).font(.system(size: 28, weight: .light)).foregroundStyle(Color.accentColor) }
                }
                .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor).opacity(0.6)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "Leihgerät verleihen" : "Leihe bearbeiten").font(.title2.bold())
                    (filled(loaner.device) ? Text(verbatim: loaner.device) : Text("Vorschau aktualisiert sich beim Tippen"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }

            group("laptopcomputer", "Gerät", .accentColor) {
                labeled("Gerät", required: true, ok: filled(loaner.device)) {
                    TextField(text: $loaner.device, prompt: Text("z. B. Leih-iPhone 13 (weiß)")) { Text(verbatim: "") }
                }
                HStack(alignment: .top, spacing: 10) {
                    labeled("Seriennummer", required: true, ok: filled(loaner.serial)) { TextField(text: $loaner.serial, prompt: Text("Seriennummer")) { Text(verbatim: "") } }
                    labeled("Service-Nummer") { TextField(text: $loaner.serviceNumber, prompt: Text(verbatim: "Reparatur-/Service-Nr.")) { Text(verbatim: "") } }
                }
            }
            group("person", "Kunde", .green) {
                HStack(alignment: .top, spacing: 10) {
                    labeled("Kunde", required: true, ok: filled(loaner.borrowerName)) { TextField(text: $loaner.borrowerName, prompt: Text("Name")) { Text(verbatim: "") } }
                    labeled("Telefon", required: true, ok: filled(loaner.borrowerPhone)) { TextField(text: $loaner.borrowerPhone, prompt: Text("Telefon")) { Text(verbatim: "") } }
                }
            }
            group("calendar", "Zeitraum", .orange) {
                HStack(alignment: .top, spacing: 10) {
                    labeled("Verliehen am") {
                        DatePicker(selection: Binding(get: { loaner.lentAt ?? Date() }, set: { loaner.lentAt = $0 }), displayedComponents: .date) { Text(verbatim: "") }.labelsHidden()
                    }
                    labeled("Rückgabe bis") {
                        if loaner.dueAt != nil {
                            DatePicker(selection: Binding(get: { loaner.dueAt ?? lentBase }, set: { loaner.dueAt = $0 }), displayedComponents: .date) { Text(verbatim: "") }.labelsHidden()
                        } else {
                            Text("ohne Frist").foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(spacing: 6) {
                    preset("1 Woche", 7); preset("2 Wochen", 14); preset("1 Monat", 30); preset("ohne Frist", nil)
                }
            }
            labeled("Notiz") { TextField(text: $loaner.note, prompt: Text("optional"), axis: .vertical) { Text(verbatim: "") }.lineLimit(2...4) }

            Text(valid ? (hasContract ? "Der Leihvertrag ist angehängt – „Drucken“ findest du auf der Karte."
                                      : "„Sichern & drucken“ sichert die Leihe und öffnet den Leihvertrag zum Ausdrucken und Unterschreiben.")
                       : "Pflicht: Gerät, Seriennummer, Kunde und Telefon ausfüllen.")
                .font(.caption).foregroundStyle(valid ? Color.secondary : Color.orange)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                // No agreement yet (new loan or an older one without a contract) → offer to save and print it in one step.
                if hasContract {
                    Button("Sichern") { save(loaner, false); dismiss() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!valid)
                } else {
                    Button("Nur sichern") { save(loaner, false); dismiss() }.disabled(!valid)
                    Button("Sichern & drucken") { save(loaner, true); dismiss() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!valid)
                }
            }.controlSize(.large)
        }
        .padding(22).frame(width: 540)
        .onAppear { if isNew && loaner.dueAt == nil { setDue(14) } }   // optimaler Default: 2 Wochen
    }

    @ViewBuilder private func group<V: View>(_ icon: String, _ title: LocalizedStringKey, _ color: Color, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text(title).font(.subheadline.weight(.semibold)) } icon: { Image(systemName: icon).foregroundStyle(color) }
            content()
        }
    }
    @ViewBuilder private func labeled<V: View>(_ label: LocalizedStringKey, required: Bool = false, ok: Bool = false, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                if required {
                    if ok { Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green) }
                    else { Text("Pflicht").font(.caption2).foregroundStyle(.orange) }
                }
            }
            content()
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(nsColor: .separatorColor).opacity(0.7)))
        }
    }
    @ViewBuilder private func preset(_ label: LocalizedStringKey, _ days: Int?) -> some View {
        if dueIs(days) { Button(label) { setDue(days) }.buttonStyle(.borderedProminent).controlSize(.small) }
        else { Button(label) { setDue(days) }.buttonStyle(.bordered).controlSize(.small) }
    }
}

/// Small ⓘ button that shows all of a loan's data at a glance in a popover ("schnell die Infos sehen").
private struct LoanerInfoButton: View {
    let loaner: Workshop.Loaner
    @State private var show = false
    var body: some View {
        Button { show.toggle() } label: { Image(systemName: "info.circle") }
            .buttonStyle(.borderless).help(Text(verbatim: "Alle Infos zu dieser Leihe"))
            .popover(isPresented: $show, arrowEdge: .bottom) { LoanerInfoCard(loaner: loaner).frame(width: 320) }
    }
}

/// The complete loan at a glance (device, service number, borrower, dates, note).
private struct LoanerInfoCard: View {
    let loaner: Workshop.Loaner
    private func day(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "" }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: loaner.device.isEmpty ? "Leihgerät" : loaner.device).font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Service-Nummer", loaner.serviceNumber)
                row("Seriennummer", loaner.serial)
                row("Kunde", loaner.borrowerName)
                row("Telefon", loaner.borrowerPhone)
                row("Verliehen", day(loaner.lentAt))
                row("Rückgabe bis", day(loaner.dueAt))
                row("Zurück am", day(loaner.returnedAt))
            }
            if !loaner.note.isEmpty {
                Divider()
                Text(verbatim: loaner.note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14)
    }
    @ViewBuilder private func row(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow {
                Text(verbatim: label).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                Text(verbatim: value).font(.callout.weight(.medium))
            }
        }
    }
}

private struct NoteEditor: View {
    @State var note: Workshop.Note
    let model: String
    let save: (Workshop.Note) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(note.id.isEmpty ? "Notiz schreiben" : "Notiz bearbeiten").font(.title2.bold())
            Form {
                TextField(text: $note.title, prompt: Text("z. B. Fehler 4013 beim Wiederherstellen")) { Text("Titel") }
                TextField(text: $note.model, prompt: Text(verbatim: model.isEmpty ? "iPhone 15 Pro" : model)) { Text("Modell") }
                TextField(text: $note.errorCode, prompt: Text(verbatim: "4013")) { Text("Fehlercode") }
                TextField("Was hat geholfen?", text: $note.body, axis: .vertical).lineLimit(4...10)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sichern") { save(note); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(note.title.trimmingCharacters(in: .whitespaces).isEmpty && note.body.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 480)
    }
}
