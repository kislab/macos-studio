import AppKit
import SwiftUI
import StudioCore

/// "Übersicht von unterwegs": tells the workshop server what this Mac is doing (current job with progress and the last
/// finished work), so the overview page shows all shop Macs – e.g. on the phone. Only while signed in to the workshop.
@MainActor final class RemoteStatus: ObservableObject {
    static let shared = RemoteStatus()
    static let enabledKey = "workshopShareStatus"
    private static let macIdKey = "workshopMacId"

    @Published var enabled = UserDefaults.standard.object(forKey: RemoteStatus.enabledKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            Task { enabled ? await send() : await remove() }
        }
    }
    @Published private(set) var lastSent: Date?

    private var job: Workshop.MacJob?
    private var recordId: String?
    private var recordLocation = ""
    private var sending = false
    private var resend = false
    private var timer: Timer?
    /// Random id of this Mac (no serial number, nothing personal).
    let macId: String = {
        if let id = UserDefaults.standard.string(forKey: RemoteStatus.macIdKey), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        UserDefaults.standard.set(id, forKey: RemoteStatus.macIdKey)
        return id
    }()
    var macName: String { Host.current().localizedName ?? "Mac" }

    func start() {
        guard timer == nil else { return }
        // Every minute, so the page can tell "online" from "off".
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in await RemoteStatus.shared.send() } }
        Task { try? await Task.sleep(nanoseconds: 5_000_000_000); await send() }
    }

    func update(title: String?, detail: String, progress: Double?) {
        let fraction = progress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        if let current = job, title == nil || title == current.title {
            let step = abs((current.progress ?? -1) - (fraction ?? -1))
            job?.progress = fraction.map { ($0 * 1000).rounded() / 1000 }
            if !detail.isEmpty { job?.detail = detail }
            // Small steps are sent at most every 15 s.
            if step >= 0.05 || Date().timeIntervalSince(lastSent ?? .distantPast) > 15 { Task { await send() } }
        } else {
            job = Workshop.MacJob(title: title ?? String(localized: "Vorgang läuft"), detail: detail, progress: fraction)
            Task { await send() }
        }
    }
    func finish() {
        job = nil
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await send() }   // after the history entry was written
    }

    func send() async {
        let store = WorkshopStore.shared
        guard enabled, let client = store.client, !store.locationId.isEmpty else { return }
        if sending { resend = true; return }
        sending = true
        defer { sending = false; if resend { resend = false; Task { await send() } } }
        if recordLocation != store.locationId { recordId = nil; recordLocation = store.locationId }
        let recent = ActivityLog.shared.entries.prefix(6).map { Workshop.MacRecent(title: $0.title, success: $0.success, date: $0.date) }
        var fields: [String: Any] = [
            "mac_id": macId, "mac_name": macName, "location_name": Workshop.locationDisplayName(store.userName),
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "jobs": Self.json(job.map { [$0] } ?? []), "recent": Self.json(Array(recent)),
        ]
        do {
            if recordId == nil {
                recordId = try await client.find(.macStatus, filter: "mac_id='\(macId)' && location='\(store.locationId)'", as: Workshop.RecordID.self).first?.id
            }
            if let id = recordId {
                do {
                    _ = try await client.save(.macStatus, id: id, fields: fields, as: Workshop.RecordID.self)
                } catch Workshop.Failure.http(404, _) {
                    recordId = nil; return
                }
            } else {
                fields["location"] = store.locationId
                recordId = try await client.save(.macStatus, id: "", fields: fields, as: Workshop.RecordID.self).id
            }
            lastSent = Date()
        } catch {
            // Server without the overview yet, or offline: try again next minute.
        }
    }

    /// "Nicht mehr zeigen": takes this Mac off the page.
    private func remove() async {
        guard let client = WorkshopStore.shared.client, let id = recordId else { return }
        try? await client.delete(.macStatus, id: id)
        recordId = nil; lastSent = nil
    }

    private static func json<T: Encodable>(_ value: T) -> Any {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) ?? []
    }
}

/// Card on the Werkstatt page: show this Mac on the overview, and where to open it.
struct RemoteStatusCard: View {
    @ObservedObject var status = RemoteStatus.shared
    @ObservedObject var store = WorkshopStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $status.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Diesen Mac in der Übersicht von unterwegs zeigen").font(.callout.weight(.semibold))
                    Text("Was dieser Mac gerade macht (Wiederherstellen, USB-Stick, Downloads) mit Fortschritt – auf einer Seite für alle Macs, auch am Handy. Anmelden dort mit dem Werkstatt-Konto.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(.switch)
            if let url = overviewURL {
                HStack(spacing: 8) {
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                    Link(url.absoluteString, destination: url).font(.caption)
                    Button("Kopieren") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }.controlSize(.small)
                    Spacer()
                    if status.enabled, let sent = status.lastSent {
                        Text(verbatim: String(localized: "zuletzt gemeldet \(sent.formatted(date: .omitted, time: .shortened))"))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(12).card(radius: 12)
    }
    private var overviewURL: URL? { store.client?.server.appendingPathComponent("uebersicht/") }
}
