import AppKit
import Foundation
import StudioCore

/// "Software-Probleme": the technician checks the whole macOS of a customer's Mac – now controlled centrally from
/// OS Studio over the internet, with no cable and nothing installed on the customer Mac.
///
/// The customer runs one short command (from osstudio.shop). The script registers a WAITING entry in the workshop
/// database and only waits – it does not start the diagnosis on its own. Here the workshop sees every waiting Mac
/// (like the rescue computers), takes it for its location, picks which checks to run (single modules or everything)
/// and starts it. The script then runs the chosen modules, posts the result back and waits for "Beenden", which
/// tells the customer the Mac is clean to hand back. Only the customer's password is ever needed.
@MainActor final class SoftwareCheckStore: ObservableObject {
    /// One selectable check module (a group in the script), with a short description for the technician.
    struct Module: Identifiable, Equatable {
        let id: Int
        let name: String
        let detail: String
    }
    static let modules: [Module] = [
        Module(id: 1, name: String(localized: "Festplatte & Speicher"),
               detail: String(localized: "Freier Speicherplatz, SMART-Zustand der Platte, Dateisystem-Prüfung, Time-Machine-Sicherung, Spotlight-Suchindex und lokale Schnappschüsse.")),
        Module(id: 2, name: String(localized: "System & Updates"),
               detail: String(localized: "Systemschutz (SIP), signiertes System, FileVault, ausstehende macOS-Updates, Systemuhr und Geräteverwaltung (MDM).")),
        Module(id: 3, name: String(localized: "Leistung & Hardware"),
               detail: String(localized: "Akkuzustand und Ladezyklen, Arbeitsspeicher-Auslagerung, Hitze-Drosselung der CPU, aktuelle Prozessorlast und Laufzeit seit dem letzten Neustart.")),
        Module(id: 4, name: String(localized: "Apps & Schadsoftware"),
               detail: String(localized: "Gatekeeper, Apples Virenschutz (XProtect), Rosetta, beschädigte oder unsignierte Programme und bekannte Werbe-/Schadsoftware im Autostart.")),
        Module(id: 5, name: String(localized: "Dienste & Logs"),
               detail: String(localized: "Hintergrund-Dienste anderer Hersteller, Dienste mit Fehlern, System-Erweiterungen, Anmeldeobjekte, Programmabstürze und Kernel-Paniken.")),
        Module(id: 6, name: String(localized: "Sicherheit vor Übergabe"),
               detail: String(localized: "Firewall, automatische Anmeldung, Gastkonto, Administrator-Konten und Fernzugriff (SSH, Bildschirmfreigabe) – alles, was vor der Rückgabe stimmen sollte.")),
        Module(id: 7, name: String(localized: "Netzwerk & Werbe-Spuren"),
               detail: String(localized: "Umgeleitete Adressen in der Hosts-Datei, Netzwerk-Proxy, DNS-Server, Login-Skripte und installierte Konfigurationsprofile.")),
    ]

    /// The one short command the customer runs. Fetches the read-only script from osstudio.shop; it then talks only
    /// to the workshop database. Same for everyone – assignment and order number happen here in OS Studio.
    let command = "curl -fsSL https://osstudio.shop/p | bash"

    @Published private(set) var sessions: [Workshop.SoftwareCheck] = []
    /// The server has no software_checks collection yet (its update has not been installed).
    @Published private(set) var needsUpdate = false
    @Published var message: String?
    @Published private(set) var busy = false

    private var workshop: WorkshopStore { .shared }
    var connected: Bool { workshop.connected }
    var userName: String { workshop.userName }
    var locationId: String { workshop.locationId }

    /// Macs that have registered and are not yet taken by a location – visible to everyone.
    /// Includes stray finished records (e.g. from tests) so they can be removed here.
    var waiting: [Workshop.SoftwareCheck] { sessions.filter { $0.isFree } }
    /// This location's own checks (being run, finished, or kept at an order).
    var mine: [Workshop.SoftwareCheck] { sessions.filter { $0.locationId == locationId && !locationId.isEmpty } }

    func put(command onClipboard: Bool = true) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string)
    }

    /// Poll the database while the tab is open: new waiting Macs appear and finished results show up by themselves.
    func watch() async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { break }
            await load()
        }
    }

    func load() async {
        guard let client = workshop.client else { return }
        do {
            let found: [Workshop.SoftwareCheck] = try await client.list(.softwareChecks, sort: "-created")
            needsUpdate = false
            if found != sessions { sessions = found }
        } catch Workshop.Failure.http(404, _) {
            needsUpdate = true
        } catch {
            // transient network errors must not disturb the list
        }
    }

    /// Takes a waiting Mac for this location.
    func assign(_ s: Workshop.SoftwareCheck) async {
        await change { client in
            // Also store the location's display name, so the customer's window can show "Zugewiesen zu <Ort>".
            let saved: Workshop.SoftwareCheck = try await client.save(.softwareChecks, id: s.id, fields: ["location": self.locationId, "assigned": self.userName])
            self.replace(saved)
        }
    }
    /// Gives a taken Mac back (visible to all locations again).
    func unassign(_ s: Workshop.SoftwareCheck) async {
        await change { client in
            let saved: Workshop.SoftwareCheck = try await client.save(.softwareChecks, id: s.id, fields: ["location": "", "assigned": ""])
            self.replace(saved)
        }
    }
    /// Starts the diagnosis on the customer Mac: the chosen modules and the (optional) order number.
    func start(_ s: Workshop.SoftwareCheck, tests: Set<Int>, title: String) async {
        let list = tests.isEmpty || tests.count == Self.modules.count ? "all" : tests.sorted().map(String.init).joined(separator: ",")
        await change { client in
            let saved: Workshop.SoftwareCheck = try await client.save(.softwareChecks, id: s.id,
                fields: ["state": "running", "tests": list, "title": title.trimmingCharacters(in: .whitespacesAndNewlines)])
            self.replace(saved)
        }
    }
    /// "Beenden": the customer Mac wipes its temporary files and shows that it is clean to hand back. The finding stays.
    func end(_ s: Workshop.SoftwareCheck) async {
        await change { client in
            let saved: Workshop.SoftwareCheck = try await client.save(.softwareChecks, id: s.id, fields: ["state": "ended"])
            self.replace(saved)
        }
    }
    /// Removes the record entirely. A free (unassigned) record is taken for this location first,
    /// because only a record that belongs to the location may be deleted.
    func delete(_ s: Workshop.SoftwareCheck) async {
        await change { client in
            if s.isFree && !self.locationId.isEmpty {
                let _: Workshop.SoftwareCheck = try await client.save(.softwareChecks, id: s.id, fields: ["location": self.locationId])
            }
            try await client.delete(.softwareChecks, id: s.id)
            self.sessions.removeAll { $0.id == s.id }
        }
    }
    /// Attaches the customer PDF to a kept check.
    func attach(pdf url: URL, to s: Workshop.SoftwareCheck) {
        guard let client = workshop.client else { return }
        Task { @MainActor in
            if let saved = try? await client.attach(.softwareChecks, id: s.id, field: "report", file: url, as: Workshop.SoftwareCheck.self) { replace(saved) }
        }
    }

    private func replace(_ s: Workshop.SoftwareCheck) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
    }
    private func change(_ work: @escaping (Workshop.Client) async throws -> Void) async {
        guard let client = workshop.client, !busy else { return }
        busy = true; defer { busy = false }
        do { try await work(client); message = nil }
        catch { message = (error as? Workshop.Failure)?.errorDescription ?? error.localizedDescription }
    }

    /// The finding of a check as the report value the PDF export expects.
    func report(_ s: Workshop.SoftwareCheck) -> SoftwareReport {
        SoftwareReport(title: s.title, machine: s.machine, serial: s.serial, macos: s.macos,
                       started: s.created.map { $0.formatted(date: .numeric, time: .shortened) } ?? "",
                       level: s.level.isEmpty ? "info" : s.level, facts: s.facts, results: s.results)
    }
}

/// The content of a finished check, in the shape the PDF export expects.
struct SoftwareReport: Codable {
    var title = ""
    var machine = ""
    var serial = ""
    var macos = ""
    var started = ""
    var level = "info"
    var facts: [[String]] = []
    var results: [[String]] = []     // [group, level, name, text]

    struct Item: Identifiable { let id = UUID(); let group: String; let level: String; let name: String; let text: String; let log: String }
    var items: [Item] { results.compactMap { $0.count >= 4 ? Item(group: $0[0], level: $0[1], name: $0[2], text: $0[3], log: $0.count >= 5 ? $0[4] : "") : nil } }
    var groups: [String] { var seen = Set<String>(); return items.map(\.group).filter { seen.insert($0).inserted } }
}
