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
    @Published private(set) var parts: [Workshop.Part] = []
    /// Stock of the other locations – only to look at.
    @Published private(set) var otherParts: [Workshop.Part] = []
    /// Other locations that have parts: (id, name), sorted by name.
    var otherLocations: [(id: String, name: String)] {
        var seen: [String: String] = [:]
        for part in otherParts where seen[part.locationId] == nil { seen[part.locationId] = Workshop.locationDisplayName(part.locationName.isEmpty ? part.locationId : part.locationName) }
        return seen.map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Part requests between locations that involve this one (asked by it or asked of it).
    @Published private(set) var requests: [Workshop.PartRequest] = []
    /// Requests from other locations still waiting for an answer here.
    var incomingOpen: [Workshop.PartRequest] { requests.filter { $0.toLocation == locationId && $0.status == .open } }
    func locationName(_ id: String) -> String {
        if id == locationId { return Workshop.locationDisplayName(userName) }
        return otherLocations.first { $0.id == id }?.name ?? String(localized: "anderer Standort")
    }
    @Published private(set) var loaners: [Workshop.Loaner] = []
    @Published private(set) var notes: [Workshop.Note] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded: Date?
    @Published var message: String?

    var connected: Bool { client?.token != nil }
    var lowParts: [Workshop.Part] { parts.filter(\.isLow) }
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
    /// Requests (servers without them yet: none). New ones from another location also come as a Mac notification.
    func refreshRequests() async {
        guard let client else { return }
        guard let list = try? await client.list(.partRequests, sort: "-created", as: Workshop.PartRequest.self) else { return }
        requests = list
        let key = "workshopSeenRequests"
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        for request in incomingOpen where !seen.contains(request.id) {
            seen.insert(request.id)
            Notifier.shared.postWorkshop(title: String(localized: "Teile-Anfrage von \(locationName(request.fromLocation))"),
                                         body: "\(request.quantity)× \(request.kind == .battery ? String(localized: "Akku") : String(localized: "Display")) \(request.model)"
                                             + (request.note.isEmpty ? "" : " – \(request.note)"))
        }
        UserDefaults.standard.set(Array(seen.suffix(300)), forKey: key)
    }
    private var requestTimer: Timer?
    /// Requests are checked every 2 minutes while signed in.
    func startRequestTimer() {
        guard requestTimer == nil else { return }
        requestTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in
            Task { @MainActor in if WorkshopStore.shared.connected { await WorkshopStore.shared.refreshRequests() } }
        }
    }

    /// Asks the location owning `part` for `quantity` of it.
    func requestPart(_ part: Workshop.Part, quantity: Int, note: String) async {
        let request = Workshop.PartRequest(fromLocation: locationId, toLocation: part.locationId, kind: part.kind, model: part.model,
                                           quality: part.quality, quantity: quantity, note: note)
        await change { client in
            let saved: Workshop.PartRequest = try await client.save(.partRequests, id: "", fields: request.fields)
            requests.insert(saved, at: 0)
        }
    }
    /// Answers or completes a request. "Mitgegeben" takes the parts out of this location's stock,
    /// "Angekommen" puts them into it (a new stock entry if there is none for that model yet).
    func setStatus(_ request: Workshop.PartRequest, _ status: Workshop.PartRequest.Status, answer: String? = nil) async {
        var fields: [String: Any] = ["status": status.rawValue]
        if let answer { fields["answer"] = answer }
        var ok = false
        await change { client in
            let saved: Workshop.PartRequest = try await client.save(.partRequests, id: request.id, fields: fields)
            if let index = requests.firstIndex(where: { $0.id == saved.id }) { requests[index] = saved }
            ok = true
        }
        guard ok else { return }
        if status == .sent, let part = request.matchingPart(in: parts) {
            await adjust(part, by: -min(request.quantity, part.stock))
        } else if status == .received {
            if let part = request.matchingPart(in: parts) {
                await adjust(part, by: request.quantity)
            } else {
                await save(Workshop.Part(kind: request.kind, model: request.model, quality: request.quality, stock: request.quantity))
            }
        }
    }
    func deleteRequest(_ request: Workshop.PartRequest) async {
        await change { client in try await client.delete(.partRequests, id: request.id); requests.removeAll { $0.id == request.id } }
    }

    func signOut() {
        WorkshopKeychain.store(nil, for: account)
        client = nil; userName = ""; locationId = ""; parts = []; otherParts = []; requests = []; loaners = []; notes = []; loaded = nil
    }

    func reload() async {
        guard let client, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            async let p: [Workshop.Part] = client.list(.parts, sort: "model,kind")
            async let l: [Workshop.Loaner] = client.list(.loaners, sort: "-lent_at")
            async let n: [Workshop.Note] = client.list(.notes, sort: "-updated")
            (parts, loaners, notes) = try await (p, l, n)
            // Older servers have no view of all locations yet: then simply nothing to show.
            let mine = locationId
            otherParts = ((try? await client.list(.partsAll, sort: "model,kind") as [Workshop.Part]) ?? []).filter { $0.locationId != mine }
            await refreshRequests()
            loaded = Date()
            message = nil
        } catch {
            handle(error)
        }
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

    // Parts
    func save(_ part: Workshop.Part) async {
        await change { client in
            let saved: Workshop.Part = try await client.save(.parts, id: part.id, fields: owned(part.fields, new: part.id.isEmpty))
            if let index = parts.firstIndex(where: { $0.id == saved.id }) { parts[index] = saved } else { parts.append(saved) }
        }
    }
    func adjust(_ part: Workshop.Part, by delta: Int) async {
        await change { client in
            // Server-side increment, so two Macs counting at once don't overwrite each other.
            let field = delta >= 0 ? "stock+" : "stock-"
            var saved: Workshop.Part = try await client.save(.parts, id: part.id, fields: [field: abs(delta)])
            if saved.stock < 0 { saved = try await client.save(.parts, id: part.id, fields: ["stock": 0]) }
            if let index = parts.firstIndex(where: { $0.id == saved.id }) { parts[index] = saved }
        }
    }
    func delete(_ part: Workshop.Part) async {
        await change { client in try await client.delete(.parts, id: part.id); parts.removeAll { $0.id == part.id } }
    }

    // Loaners
    func save(_ loaner: Workshop.Loaner) async {
        await change { client in
            let saved: Workshop.Loaner = try await client.save(.loaners, id: loaner.id, fields: owned(loaner.fields, new: loaner.id.isEmpty))
            if let index = loaners.firstIndex(where: { $0.id == saved.id }) { loaners[index] = saved } else { loaners.insert(saved, at: 0) }
        }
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

/// "Werkstatt": shared iPhone parts stock, loaner devices with documents and team notes from the workshop server.
struct WorkshopView: View {
    @ObservedObject var store = WorkshopStore.shared
    @ObservedObject var monitor: DeviceMonitor
    @State private var tab = 0
    @State private var password = ""
    @State private var showServer = WorkshopStore.shared.serverText.trimmingCharacters(in: .whitespaces) != Workshop.defaultServer
    @State private var query = ""
    @State private var partKind = 0
    /// "" = own stock (editable), else another location's id (read-only).
    @State private var stockLocation = ""
    @State private var loanerFilter = 0
    @State private var editPart: Workshop.Part?
    @State private var askPart: Workshop.Part?
    @State private var editLoaner: Workshop.Loaner?
    @State private var editNote: Workshop.Note?
    @State private var confirmDelete: (() -> Void)?
    @State private var deleteTitle = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PageHeader(title: String(localized: "Werkstatt"),
                           subtitle: String(localized: "iPhone-Teile, Leihgeräte und Team-Notizen deines Standorts – auf allen Macs dort gleich."))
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
            if store.connected { content } else { connectCard; Spacer() }
        }
        .task(id: store.connected) {
            // Fresh numbers while the page is open (other Macs change them too).
            while store.connected, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { await store.reload() }
            }
        }
        .sheet(item: $editPart) { part in PartEditor(part: part) { saved in Task { await store.save(saved) } } }
        .sheet(item: $askPart) { part in
            PartRequestSheet(part: part, location: store.locationName(part.locationId)) { quantity, note in
                Task { await store.requestPart(part, quantity: quantity, note: note) }
            }
        }
        .sheet(item: $editLoaner) { loaner in LoanerEditor(loaner: loaner) { saved in Task { await store.save(saved) } } }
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
            Text("Jeder Standort hat ein eigenes Konto und sieht nur seine eigenen Teile, Leihgeräte und Notizen. Melde dich einmal pro Mac mit dem Benutzer deines Standorts an – das Passwort wird nicht gespeichert, nur die Anmeldung im Schlüsselbund.")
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
                FilterChips(options: [String(localized: "iPhone-Teile"), String(localized: "Leihgeräte"), String(localized: "Team-Notizen")], selection: $tab)
                Spacer()
                Button {
                    switch tab {
                    case 0: editPart = Workshop.Part(kind: partKind == 2 ? .battery : .display, model: currentModel ?? "", quality: "Original")
                    case 1: editLoaner = Workshop.Loaner()
                    default: editNote = Workshop.Note(model: currentModel ?? "")
                    }
                } label: { Label(tab == 0 ? "Teil hinzufügen" : tab == 1 ? "Leihgerät verleihen" : "Notiz schreiben", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(tab == 0 && !stockLocation.isEmpty)
            }
            SearchField(prompt: String(localized: "Modell, Name, Seriennummer oder Fehlercode suchen"), text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    switch tab {
                    case 0: partsList
                    case 1: loanerList
                    default: notesList
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: Parts

    @ViewBuilder private var partsList: some View {
        requestList
        if !store.otherLocations.isEmpty {
            HStack(spacing: 8) {
                Text("Lager").font(.callout).foregroundStyle(.secondary)
                Picker("Lager", selection: $stockLocation) {
                    Text(verbatim: String(localized: "Mein Lager (\(Workshop.locationDisplayName(store.userName)))")).tag("")
                    ForEach(store.otherLocations, id: \.id) { location in
                        Label(location.name, systemImage: "eye").tag(location.id)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
            }
        }
        if !stockLocation.isEmpty, store.otherLocations.contains(where: { $0.id == stockLocation }) {
            otherStock
        } else {
            ownStock
        }
    }
    /// Another location's stock: same list, only to look at.
    @ViewBuilder private var otherStock: some View {
        HStack {
            Picker("Art", selection: $partKind) {
                Text("Alle").tag(0); Text("Displays").tag(1); Text("Akkus").tag(2)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            Label("Nur ansehen – ändern geht nur im eigenen Lager", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
        }
        let shown = store.otherParts.filter { part in
            part.locationId == stockLocation
                && (partKind == 0 || (partKind == 1 && part.kind == .display) || (partKind == 2 && part.kind == .battery))
                && part.matches(query)
        }
        if shown.isEmpty { empty(String(localized: "Nichts gefunden.")) }
        ForEach(shown) { part in partRow(part, readOnly: true) }
    }
    @ViewBuilder private var ownStock: some View {
        HStack {
            Picker("Art", selection: $partKind) {
                Text("Alle").tag(0); Text("Displays").tag(1); Text("Akkus").tag(2)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            if !store.lowParts.isEmpty {
                Label("\(store.lowParts.count) knapp", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout.weight(.semibold))
            }
        }
        if let model = currentModel { deviceMatch(model) }
        let shown = store.parts.filter { part in
            (partKind == 0 || (partKind == 1 && part.kind == .display) || (partKind == 2 && part.kind == .battery))
                && part.matches(query)
        }
        if shown.isEmpty {
            empty(store.parts.isEmpty ? String(localized: "Noch keine Teile. Lege Displays und Akkus mit „Teil hinzufügen“ an.") : String(localized: "Nichts gefunden."))
        }
        ForEach(shown) { part in partRow(part, readOnly: false) }
        PrintBookingCard().padding(.top, 6)
        RemoteStatusCard()
    }
    private func deviceMatch(_ model: String) -> some View {
        let display = store.parts.filter { $0.kind == .display && $0.fits(model) }.reduce(0) { $0 + $1.stock }
        let battery = store.parts.filter { $0.kind == .battery && $0.fits(model) }.reduce(0) { $0 + $1.stock }
        return HStack(spacing: 10) {
            Image(systemName: "iphone").foregroundStyle(Color.accentColor)
            Text("Angeschlossen: \(model)").font(.callout.weight(.semibold))
            Text("Displays: \(display)").foregroundStyle(display > 0 ? Color.green : Color.red)
            Text("Akkus: \(battery)").foregroundStyle(battery > 0 ? Color.green : Color.red)
            Spacer()
        }
        .font(.callout).padding(10).card(radius: 10, tint: .accentColor)
    }
    private func partRow(_ part: Workshop.Part, readOnly: Bool) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: part.kind == .display ? "iphone.gen3" : "battery.75percent", color: part.isLow ? .orange : .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(part.model.isEmpty ? String(localized: "Ohne Modell") : part.model).font(.headline)
                    Text(part.kind == .display ? "Display" : "Akku").font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
                }
                Text(verbatim: [part.quality, part.supplier, part.partNumber].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !part.serialList.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "number").font(.caption2).foregroundStyle(.secondary)
                        Text(verbatim: part.serialList.joined(separator: " · "))
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }.help("Seriennummern")
                }
                if !part.note.isEmpty { Text(part.note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            if part.isLow { Text("knapp").font(.caption.weight(.bold)).foregroundStyle(.orange) }
            if readOnly {
                Button("Anfragen …") { askPart = part }.controlSize(.small)
                    .help("Diesen Standort bitten, dir das Teil mitzubringen oder zu schicken")
                    .disabled(part.stock <= 0)
                Text(verbatim: "\(part.stock)").font(.title3.monospacedDigit().weight(.semibold)).frame(minWidth: 34)
                    .foregroundStyle(part.isLow ? Color.orange : Color.primary)
                    .help("Bestand – nur ansehen")
            } else {
                Button { Task { await store.adjust(part, by: -1) } } label: { Image(systemName: "minus") }
                    .help("Eins entnommen").disabled(part.stock <= 0)
                Text(verbatim: "\(part.stock)").font(.title3.monospacedDigit().weight(.semibold)).frame(minWidth: 34)
                    .foregroundStyle(part.isLow ? Color.orange : Color.primary)
                Button { Task { await store.adjust(part, by: 1) } } label: { Image(systemName: "plus") }.help("Eins dazu")
                Menu {
                    Button("Bearbeiten …") { editPart = part }
                    Button("Löschen …", role: .destructive) { ask(String(localized: "„\(part.model)“ löschen?")) { Task { await store.delete(part) } } }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
        }
        .padding(12).card(radius: 12)
        .contentShape(Rectangle()).onTapGesture(count: 2) { if !readOnly { editPart = part } }
    }

    // MARK: Requests between locations

    /// Open requests (both directions) and those finished in the last 3 days.
    @ViewBuilder private var requestList: some View {
        let recent = Date().addingTimeInterval(-3 * 86400)
        let shown = store.requests.filter { $0.isOpen || ($0.updated ?? .distantPast) > recent }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Anfragen zwischen den Standorten", systemImage: "arrow.left.arrow.right").font(.callout.weight(.semibold))
                ForEach(shown) { request in requestRow(request) }
            }
            .padding(12).card(radius: 12, tint: store.incomingOpen.isEmpty ? nil : .accentColor)
        }
    }
    private func requestRow(_ request: Workshop.PartRequest) -> some View {
        let incoming = request.toLocation == store.locationId
        let other = store.locationName(incoming ? request.fromLocation : request.toLocation)
        let part = request.kind == .battery ? String(localized: "Akku") : String(localized: "Display")
        let state: String = switch request.status {
        case .open: incoming ? String(localized: "wartet auf deine Antwort") : String(localized: "angefragt")
        case .accepted: incoming ? String(localized: "du bringst es mit") : String(localized: "\(other) bringt es mit")
        case .sent: incoming ? String(localized: "mitgegeben") : String(localized: "unterwegs – bei Ankunft bestätigen")
        case .received: String(localized: "angekommen")
        case .declined: String(localized: "geht nicht")
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: incoming ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                .foregroundStyle(incoming ? Color.accentColor : Color.secondary).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(request.quantity)× \(part) \(request.model)" + (request.quality.isEmpty ? "" : " (\(request.quality))"))
                    .font(.callout.weight(.medium))
                Text(verbatim: (incoming ? String(localized: "von \(other)") : String(localized: "an \(other)")) + " · " + state
                     + (request.created.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                    .font(.caption).foregroundStyle(request.status == .declined ? Color.orange : Color.secondary)
                if !request.note.isEmpty { Text(verbatim: "„\(request.note)“").font(.caption).foregroundStyle(.secondary) }
                if !request.answer.isEmpty { Text(verbatim: String(localized: "Antwort: \(request.answer)")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if incoming {
                switch request.status {
                case .open:
                    Button("Bringe ich mit") { Task { await store.setStatus(request, .accepted) } }.controlSize(.small)
                    Button("Geht nicht") { Task { await store.setStatus(request, .declined) } }.controlSize(.small)
                case .accepted:
                    Button("Mitgegeben") { Task { await store.setStatus(request, .sent) } }.controlSize(.small)
                        .help("Nimmt \(request.quantity) aus deinem Lager")
                default: EmptyView()
                }
            } else {
                switch request.status {
                case .open, .accepted:
                    Button("Zurückziehen") { Task { await store.deleteRequest(request) } }.controlSize(.small)
                case .sent:
                    Button("Angekommen") { Task { await store.setStatus(request, .received) } }.controlSize(.small)
                        .help("Legt \(request.quantity) in dein Lager")
                case .received, .declined:
                    Button("Entfernen") { Task { await store.deleteRequest(request) } }.controlSize(.small)
                }
            }
        }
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
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                IconTile(symbol: loaner.isOpen ? "arrow.up.forward.app" : "checkmark.circle", color: overdue ? .red : loaner.isOpen ? .accentColor : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(loaner.device.isEmpty ? String(localized: "Leihgerät") : loaner.device).font(.headline)
                    Text(verbatim: [loaner.borrowerName, loaner.borrowerPhone, loaner.serial].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let lent = loaner.lentAt { Text("seit \(lent.formatted(date: .abbreviated, time: .omitted))").font(.caption) }
                    if let returned = loaner.returnedAt {
                        Text("zurück am \(returned.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.green)
                    } else if let due = loaner.dueAt {
                        Text(overdue ? "überfällig seit \(due.formatted(date: .abbreviated, time: .omitted))" : "bis \(due.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption.weight(overdue ? .bold : .regular)).foregroundStyle(overdue ? Color.red : Color.secondary)
                    }
                }
                Button(loaner.isOpen ? "Zurückgegeben" : "Wieder verliehen") { Task { await store.markReturned(loaner, loaner.isOpen) } }
                Menu {
                    Button("Dokument hinzufügen …") { pickDocuments(for: loaner) }
                    Button("Bearbeiten …") { editLoaner = loaner }
                    Button("Löschen …", role: .destructive) { ask(String(localized: "Leihe „\(loaner.device)“ löschen?")) { Task { await store.delete(loaner) } } }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            HStack(spacing: 6) {
                ForEach(loaner.documents, id: \.self) { name in
                    Menu {
                        Button("Öffnen") { Task { await store.open(name, of: loaner) } }
                        Button("Entfernen …", role: .destructive) { ask(String(localized: "Dokument entfernen?")) { Task { await store.detach(name, from: loaner) } } }
                    } label: { Label(Self.displayName(name), systemImage: "doc.text") } primaryAction: { Task { await store.open(name, of: loaner) } }
                        .menuStyle(.borderedButton).fixedSize()
                }
                Button { pickDocuments(for: loaner) } label: {
                    Label(loaner.documents.isEmpty ? "Leihvertrag hinzufügen …" : "Dokument …", systemImage: "paperclip")
                }
                .help("PDF oder Foto, z. B. den unterschriebenen Leihvertrag oder das Übergabeprotokoll")
                if !loaner.note.isEmpty { Text(loaner.note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.leading, 42)
        }
        .padding(12).card(radius: 12, tint: overdue ? .red : nil)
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
                let am = model.map { Workshop.Part(model: a.model).fits($0) } ?? false
                let bm = model.map { Workshop.Part(model: b.model).fits($0) } ?? false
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

private struct PartEditor: View {
    @State var part: Workshop.Part
    let save: (Workshop.Part) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(part.id.isEmpty ? "Teil hinzufügen" : "Teil bearbeiten").font(.title2.bold())
            Form {
                Picker("Art", selection: $part.kind) { Text("Display").tag(Workshop.PartKind.display); Text("Akku").tag(Workshop.PartKind.battery) }
                    .pickerStyle(.segmented)
                TextField(text: $part.model, prompt: Text(verbatim: "iPhone 15 Pro")) { Text("Modell") }
                // Tab from the model lands on the quantity; ↑/↓ change it.
                LabeledContent("Bestand") {
                    HStack(spacing: 6) {
                        CountField(value: $part.stock, range: 0...9999).frame(width: 70)
                        Text("↑ ↓ ändern").font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Warnen ab") { CountField(value: $part.minStock, range: 0...999).frame(width: 70) }
                Picker("Qualität", selection: $part.quality) {
                    Text("Original").tag("Original")
                    if !part.quality.isEmpty && part.quality != "Original" { Text(verbatim: part.quality).tag(part.quality) }
                    Text("Ohne Angabe").tag("")
                }
                TextField("Lieferant", text: $part.supplier)
                TextField("Teilenummer", text: $part.partNumber)
                VStack(alignment: .leading, spacing: 4) {
                    TextField(text: $part.serials, prompt: Text("Eine Seriennummer pro Zeile"), axis: .vertical) { Text("Seriennummern") }
                        .lineLimit(3...8).font(.body.monospaced())
                    let count = part.serialList.count
                    if count > 0 && count != part.stock {
                        Button("Bestand auf \(count) setzen") { part.stock = count }.controlSize(.small)
                    }
                }
                TextField("Notiz", text: $part.note, axis: .vertical).lineLimit(2...4)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sichern") { save(part); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(part.model.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 460)
    }
}

private struct LoanerEditor: View {
    @State var loaner: Workshop.Loaner
    let save: (Workshop.Loaner) -> Void
    @Environment(\.dismiss) private var dismiss

    private var hasDue: Binding<Bool> {
        Binding(get: { loaner.dueAt != nil }, set: { loaner.dueAt = $0 ? (loaner.dueAt ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())) : nil })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loaner.id.isEmpty ? "Leihgerät verleihen" : "Leihe bearbeiten").font(.title2.bold())
            Form {
                TextField(text: $loaner.device, prompt: Text("z. B. Leih-iPhone 13 (weiß)")) { Text("Gerät") }
                TextField("Seriennummer", text: $loaner.serial)
                TextField("Kunde", text: $loaner.borrowerName)
                TextField("Telefon", text: $loaner.borrowerPhone)
                DatePicker("Verliehen am", selection: Binding(get: { loaner.lentAt ?? Date() }, set: { loaner.lentAt = $0 }), displayedComponents: .date)
                Toggle("Rückgabe bis", isOn: hasDue)
                if let due = loaner.dueAt {
                    DatePicker("Rückgabe bis", selection: Binding(get: { due }, set: { loaner.dueAt = $0 }), displayedComponents: .date).labelsHidden()
                }
                TextField("Notiz", text: $loaner.note, axis: .vertical).lineLimit(2...4)
            }
            Text("Den unterschriebenen Leihvertrag hängst du nach dem Sichern über „Leihvertrag hinzufügen …“ an.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sichern") { save(loaner); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(loaner.device.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 460)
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

/// Number field that is reachable with Tab and changes with ↑/↓ (⇧ for steps of 10); typing a number works too.
private struct CountField: NSViewRepresentable {
    @Binding var value: Int
    let range: ClosedRange<Int>

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: "\(value)")
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.bezelStyle = .roundedBezel
        field.delegate = context.coordinator
        field.setAccessibilityLabel(String(localized: "Menge"))  // label set by the row
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil || Int(field.stringValue) != value { field.stringValue = "\(value)" }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CountField
        init(_ parent: CountField) { self.parent = parent }
        private func set(_ new: Int, in field: NSControl) {
            let clamped = min(max(new, parent.range.lowerBound), parent.range.upperBound)
            parent.value = clamped
            field.stringValue = "\(clamped)"
            (field.currentEditor() as? NSTextView)?.selectAll(nil)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            switch selector {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveUpAndModifySelection(_:)):
                set(parent.value + (shift ? 10 : 1), in: control); return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)):
                set(parent.value - (shift ? 10 : 1), in: control); return true
            default: return false
            }
        }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let digits = field.stringValue.filter(\.isNumber)
            if digits != field.stringValue { field.stringValue = digits }
            if let number = Int(digits) { parent.value = min(max(number, parent.range.lowerBound), parent.range.upperBound) }
        }
        func controlTextDidEndEditing(_ note: Notification) {
            (note.object as? NSTextField)?.stringValue = "\(parent.value)"
        }
    }
}

/// "Anfragen …": how many, and a note for the other location.
struct PartRequestSheet: View {
    let part: Workshop.Part
    let location: String
    let send: (Int, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var quantity = 1
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: String(localized: "Bei \(location) anfragen")).font(.title3.weight(.semibold))
            Text(verbatim: "\(part.kind == .battery ? String(localized: "Akku") : String(localized: "Display")) \(part.model)"
                 + (part.quality.isEmpty ? "" : " · \(part.quality)") + " · " + String(localized: "dort \(part.stock) auf Lager"))
                .foregroundStyle(.secondary)
            Stepper(value: $quantity, in: 1...max(1, min(part.stock, 20))) { Text("Anzahl: \(quantity)") }
            TextField("Notiz, z. B. „für Kunde morgen früh“", text: $note).textFieldStyle(.roundedBorder)
            Text("\(location) sieht die Anfrage in OS Studio und bekommt eine Mitteilung. Das Lager ändert sich erst beim Mitgeben und Ankommen.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Anfragen") { send(quantity, note); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 420)
    }
}
