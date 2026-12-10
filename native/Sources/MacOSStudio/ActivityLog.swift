import AppKit
import SwiftUI
import StudioCore
import UniformTypeIdentifiers
import UserNotifications

/// Records every finished task in the history ("Verlauf") and tells macOS to show a notification for it.
@MainActor final class ActivityLog: ObservableObject {
    static let shared = ActivityLog()
    private static let key = "activityHistory"
    @Published private(set) var entries: [HistoryEntry] = HistoryLog.decode(UserDefaults.standard.data(forKey: ActivityLog.key))

    func record(_ kind: HistoryEntry.Kind, _ title: String, detail: String = "", success: Bool) {
        let entry = HistoryEntry(kind: kind, title: title, detail: detail, success: success)
        entries = HistoryLog.adding(entry, to: entries)
        save()
        Notifier.shared.post(entry)
    }
    func remove(_ entry: HistoryEntry) { entries.removeAll { $0.id == entry.id }; save() }
    func clear() { entries = []; save() }
    private func save() { UserDefaults.standard.set(HistoryLog.encode(entries), forKey: Self.key) }

    /// First non-empty line, at most 200 characters – error texts can be long logs.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.count > 200 ? String(line.prefix(199)) + "…" : line
    }

    static func kindName(_ kind: HistoryEntry.Kind) -> String {
        switch kind {
        case .macOS: String(localized: "macOS-Installer")
        case .usb: String(localized: "USB-Stick")
        case .firmware: String(localized: "Firmware")
        case .flash: String(localized: "Flashen")
        case .repair: String(localized: "Reparieren")
        case .tweaks: "MacTweaks"
        case .report: String(localized: "Bericht")
        }
    }
    static func symbol(_ kind: HistoryEntry.Kind) -> String {
        switch kind {
        case .macOS: "arrow.down.circle"
        case .usb: "externaldrive"
        case .firmware: "arrow.down.app"
        case .flash: "bolt.fill"
        case .repair: "bandage"
        case .tweaks: "wrench.and.screwdriver"
        case .report: "doc.richtext"
        }
    }

    /// Saves the shown entries as a table for Excel/Numbers, e.g. as proof for a customer.
    func export(_ list: [HistoryEntry]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = String(localized: "OS Studio Verlauf \(day).csv")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = HistoryLog.csv(list,
            header: [String(localized: "Datum"), String(localized: "Art"), String(localized: "Vorgang"), String(localized: "Details"), String(localized: "Ergebnis")],
            kindName: Self.kindName,
            resultName: { $0 ? String(localized: "Erfolgreich") : String(localized: "Fehlgeschlagen") },
            date: { $0.formatted(date: .numeric, time: .shortened) })
        do { try Data(text.utf8).write(to: url, options: .atomic); NSWorkspace.shared.activateFileViewerSelecting([url]) }
        catch {
            let alert = NSAlert(); alert.messageText = String(localized: "Export fehlgeschlagen"); alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

/// macOS notifications when a long task ends. Shown only when OS Studio is not in front, so they never
/// repeat what is already on screen. Asks for permission the first time one is needed.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// Notifications need a real app bundle (not `swift run`).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? UNUserNotificationCenter.current() : nil
    }
    /// Set at launch; clicking a notification opens the history page.
    weak var model: StudioModel?
    func setUp(_ model: StudioModel) { self.model = model; center?.delegate = self }

    var enabled: Bool { UserDefaults.standard.object(forKey: AppSettings.notifyKey) as? Bool ?? true }
    private var windowInFront: Bool {
        NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    func post(_ entry: HistoryEntry) {
        guard enabled, !windowInFront, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = entry.success ? String(localized: "Fertig: \(entry.title)") : String(localized: "Fehlgeschlagen: \(entry.title)")
        content.body = entry.detail
        content.sound = .default
        let request = UNNotificationRequest(identifier: entry.id.uuidString, content: content, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    /// Workshop booking as a normal Mac notification (clicking it opens the Werkstatt page); also while OS Studio is in front.
    func postWorkshop(title: String, body: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "workshop-" + UUID().uuidString, content: content, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    /// For the settings page: nil = not asked yet or unavailable.
    func authorization() async -> UNAuthorizationStatus? {
        guard let center else { return nil }
        return await center.notificationSettings().authorizationStatus
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
    /// Clicking a notification brings the window back, also after it was closed (app kept in the menu bar).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix("main") == true }) {
                window.makeKeyAndOrderFront(nil)
            } else {
                // Re-opening the running app makes SwiftUI create a new main window.
                NSWorkspace.shared.open(Bundle.main.bundleURL)
            }
            self.model?.section = response.notification.request.identifier.hasPrefix("workshop-") ? "workshop" : "history"
        }
    }
}

/// "Verlauf": finished tasks with date, device/version and result; filter, export as CSV, delete.
struct HistoryView: View {
    @ObservedObject var log = ActivityLog.shared
    @State private var filter = 0
    @State private var query = ""
    @State private var confirmClear = false

    private var shown: [HistoryEntry] {
        log.entries.filter { entry in
            let kindOK: Bool = switch filter {
            case 1: [.macOS, .usb].contains(entry.kind)
            case 2: [.firmware, .flash, .repair].contains(entry.kind)
            case 3: entry.kind == .tweaks
            case 4: entry.kind == .report
            case 5: !entry.success
            default: true
            }
            return kindOK && (query.isEmpty || "\(entry.title) \(entry.detail)".localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PageHeader(title: String(localized: "Verlauf"), subtitle: String(localized: "Was wann gemacht wurde – Downloads, USB-Sticks, Flashen, MacTweaks und Berichte."))
                Spacer()
                Button { log.export(shown) } label: { Label("Als CSV exportieren …", systemImage: "square.and.arrow.up") }
                    .disabled(shown.isEmpty)
                Button(role: .destructive) { confirmClear = true } label: { Label("Leeren …", systemImage: "trash") }
                    .disabled(log.entries.isEmpty)
            }
            HStack(spacing: 12) {
                FilterChips(options: [String(localized: "Alle"), "Mac", String(localized: "iPhone & iPad"), "MacTweaks", String(localized: "Berichte"), String(localized: "Fehlgeschlagen")], selection: $filter)
                Spacer()
                SearchField(prompt: String(localized: "Kunde, Auftrag, Gerät …"), text: $query).frame(maxWidth: 260)
            }
            if shown.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 36)).foregroundStyle(.tertiary)
                    Text(log.entries.isEmpty ? String(localized: "Noch nichts erledigt") : String(localized: "Keine Einträge für diesen Filter")).font(.headline)
                    Text("Fertige und fehlgeschlagene Vorgänge erscheinen hier automatisch.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 260).card()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.day) { group in
                            Text(group.day).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.top, 14).padding(.bottom, 6).padding(.horizontal, 4)
                            VStack(spacing: 0) {
                                ForEach(group.entries) { entry in
                                    row(entry)
                                    if entry.id != group.entries.last?.id { Divider().padding(.leading, 58) }
                                }
                            }.card()
                        }
                    }.padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog("Gesamten Verlauf löschen?", isPresented: $confirmClear) {
            Button("Verlauf löschen", role: .destructive) { log.clear() }
        } message: { Text("Alle \(log.entries.count) Einträge werden entfernt. Das lässt sich nicht rückgängig machen.") }
    }

    private var groups: [(day: String, entries: [HistoryEntry])] {
        var result: [(day: String, entries: [HistoryEntry])] = []
        for entry in shown {
            let day = Calendar.current.isDateInToday(entry.date) ? String(localized: "Heute")
                : Calendar.current.isDateInYesterday(entry.date) ? String(localized: "Gestern")
                : entry.date.formatted(date: .complete, time: .omitted)
            if result.last?.day == day { result[result.count - 1].entries.append(entry) } else { result.append((day, [entry])) }
        }
        return result
    }

    private func row(_ entry: HistoryEntry) -> some View {
        HStack(spacing: 14) {
            IconTile(symbol: ActivityLog.symbol(entry.kind), color: entry.success ? .accentColor : .red, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title).font(.headline).textSelection(.enabled)
                Text(verbatim: [ActivityLog.kindName(entry.kind), entry.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Text(verbatim: entry.date.formatted(date: .omitted, time: .shortened)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            StatusBadge(text: entry.success ? String(localized: "Erfolgreich") : String(localized: "Fehlgeschlagen"), color: entry.success ? .green : .red)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contextMenu {
            Button("Eintrag kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(entry.date.formatted(date: .numeric, time: .shortened)) · \(entry.title)" + (entry.detail.isEmpty ? "" : " · \(entry.detail)"), forType: .string)
            }
            Button("Eintrag entfernen", role: .destructive) { log.remove(entry) }
        }
    }
}
