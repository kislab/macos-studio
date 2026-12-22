import AppKit
import StudioCore
import SwiftUI

/// Download of SystemRescue on "Installer laden": loaded into the firmware folder and checked against the project's SHA-256.
@MainActor final class RescueStore: ObservableObject {
    static let shared = RescueStore()
    @Published private(set) var item = SystemRescue.fallback
    @Published private(set) var downloading = false
    @Published private(set) var progress: Double?            // 0…100
    @Published private(set) var phase = ""
    @Published var error: String?
    private var written: Int64 = 0
    private var download: PackageDownload?
    private var cancelled = false
    private var loaded = false

    private func target(_ item: SystemRescue) -> URL { FirmwareStore.shared.folder.appendingPathComponent(item.fileName) }
    private func resumeFile(_ item: SystemRescue) -> URL { URL(fileURLWithPath: target(item).path + ".resume") }
    /// The finished image, if it is already in the folder. A file of another size is incomplete.
    var file: URL? {
        let url = target(item)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else { return nil }
        return item.bytes == nil || item.bytes == size ? url : nil
    }
    var canResume: Bool { file == nil && FileManager.default.fileExists(atPath: resumeFile(item).path) }

    /// Newest version from the project's website; without a connection the known version stays.
    func load() async {
        guard !loaded, !downloading else { return }
        guard let html = await Self.text(SystemRescue.page), let version = SystemRescue.newestVersion(html: html) else { return }
        let known = version == SystemRescue.fallback.version ? SystemRescue.fallback : SystemRescue(version: version, sha256: nil, bytes: nil)
        let hash = await Self.text(known.checksumURL).flatMap { SystemRescue.checksum(text: $0, fileName: known.fileName) }
        var request = URLRequest(url: known.url, timeoutInterval: 20); request.httpMethod = "HEAD"
        let response = (try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse
        let size = response?.statusCode == 200 ? response.map(\.expectedContentLength).flatMap { $0 > 0 ? $0 : nil } : nil
        guard !downloading else { return }
        item = SystemRescue(version: version, sha256: hash ?? known.sha256, bytes: size ?? known.bytes)
        loaded = hash != nil
    }
    private static func text(_ url: URL) async -> String? {
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func start() async {
        guard !downloading, file == nil else { return }
        await load()
        let item = item, target = target(item), partial = URL(fileURLWithPath: target.path + ".download"), resume = resumeFile(item)
        guard let expected = item.sha256 else {
            error = String(localized: "Die Prüfsumme von SystemRescue \(item.version) ist gerade nicht abrufbar. Bitte später erneut versuchen."); return
        }
        if let bytes = item.bytes, !Disk.hasSpace(forPath: target.deletingLastPathComponent().path, need: bytes) {
            error = String(localized: "Nicht genügend Speicherplatz in „\(target.deletingLastPathComponent().lastPathComponent)“.\nBenötigt: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), frei: \(ByteCountFormatter.string(fromByteCount: Disk.freeBytes(forPath: target.deletingLastPathComponent().path) ?? 0, countStyle: .file)).")
            return
        }
        downloading = true; cancelled = false; progress = 0
        phase = String(localized: "SystemRescue wird geladen …")
        let downloader = PackageDownload(); download = downloader
        defer { downloading = false; download = nil; progress = nil }
        do {
            _ = try await downloader.run(item.url, to: partial, resumeFrom: try? Data(contentsOf: resume)) { [weak self] written, total in
                Task { @MainActor in self?.report(written, total) }
            }
            try? FileManager.default.removeItem(at: resume)
            if cancelled { throw URLError(.cancelled) }
            phase = String(localized: "Prüfsumme wird geprüft …"); progress = nil
            let actual = try await Task.detached(priority: .userInitiated) { try SystemRescue.sha256(of: partial) }.value
            if cancelled { throw URLError(.cancelled) }
            guard actual == expected else {
                throw NSError(domain: "SystemRescue", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Die Prüfsumme stimmt nicht mit der Angabe von system-rescue.org überein. Die Datei wurde gelöscht; bitte erneut laden.")])
            }
            try? FileManager.default.removeItem(at: target)          // only an incomplete file can be here
            try FileManager.default.moveItem(at: partial, to: target)
            phase = String(localized: "Fertig · Prüfsumme bestätigt · gespeichert in „\(target.deletingLastPathComponent().lastPathComponent)“")
            ActivityLog.shared.record(.macOS, "SystemRescue \(item.version)", detail: target.path, success: true)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            if let data = downloader.resumeData { try? data.write(to: resume, options: .atomic) }
            else { try? FileManager.default.removeItem(at: resume) }
            phase = ""
            if cancelled || (error as? URLError)?.code == .cancelled { return }
            ActivityLog.shared.record(.macOS, "SystemRescue \(item.version)", detail: ActivityLog.firstLine(error.localizedDescription), success: false)
            self.error = String(localized: "Download fehlgeschlagen.\n\(error.localizedDescription)")
        }
    }
    func cancel() { cancelled = true; download?.cancel() }
    private func report(_ written: Int64, _ total: Int64) {
        guard downloading, download != nil, total > 0, progress != nil else { return }
        let value = Double(written) / Double(total) * 100
        // Late reports arrive out of order; redraw only on visible steps.
        if value - (progress ?? 0) >= 0.5 || value >= 100 { progress = min(value, 100) }
    }
}

/// Card "Alternative: SystemRescue" on "Installer laden".
struct RescueCard: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var store = RescueStore.shared
    @State private var writing = false
    @ObservedObject private var firmware = FirmwareStore.shared      // the save folder can change

    static func matches(_ query: String) -> Bool {
        query.isEmpty || "systemrescue system rescue linux rettung alternative iso \(SystemRescue.fallback.version)".localizedCaseInsensitiveContains(query)
    }
    var body: some View {
        let file = store.file
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                IconTile(symbol: "lifepreserver", color: .orange, size: 58)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(verbatim: "SystemRescue \(store.item.version)").font(.headline)
                        StatusBadge(text: String(localized: "Alternative"), color: .orange)
                        if file != nil { StatusBadge(text: String(localized: "Geladen"), color: .green) }
                    }
                    Text("Linux-Rettungssystem zum Daten sichern, Festplatten prüfen und Partitionen reparieren.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(verbatim: [store.item.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                                    String(localized: "für Intel-Macs und PCs, nicht für Apple-Chip")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if store.downloading {
                    PercentText(value: store.progress)
                    Button("Abbrechen", role: .cancel) { store.cancel() }
                } else if let file {
                    Button("Im Finder zeigen", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    Button("Auf USB schreiben …", systemImage: "externaldrive.badge.plus") { writing = true }
                        .buttonStyle(.borderedProminent).disabled(studio.busy || studio.loading || studio.scanning || store.item.sha256 == nil)
                } else {
                    Button(store.canResume ? "Fortsetzen" : "Laden", systemImage: store.canResume ? "arrow.clockwise" : "arrow.down") { Task { await store.start() } }
                        .help("Lädt die ISO-Datei von system-rescue.org und prüft sie")
                }
            }
            if store.downloading { StudioBar(value: store.progress.map { $0 / 100 }, color: .orange) }
            if !store.phase.isEmpty { Text(store.phase).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16).card()
        .task { await store.load() }
        .sheet(isPresented: $writing) {
            if let file { RescueWriteSheet(studio: studio, item: store.item, file: file) }
        }
        .alert("Hinweis", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// Choose the stick, see what is on it, confirm the erase.
private struct RescueWriteSheet: View {
    @ObservedObject var studio: StudioModel
    let item: SystemRescue
    let file: URL
    @Environment(\.dismiss) private var dismiss
    @State private var targets: [ImageTarget] = []
    @State private var selected = ""
    @State private var searching = true
    @State private var problem: String?

    private var target: ImageTarget? { targets.first { $0.id == selected } }
    private var tooSmall: Bool { target.map { $0.bytes < (item.bytes ?? 0) } ?? false }
    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("SystemRescue \(item.version) auf USB schreiben", systemImage: "externaldrive.badge.plus").font(.title2.bold())
            HStack {
                Picker("USB-Laufwerk", selection: $selected) {
                    Text("Bitte auswählen").tag("")
                    ForEach(targets) { Text(verbatim: "\($0.title) · \(Self.size($0.bytes))").tag($0.id) }
                }.disabled(searching)
                if searching { ProgressView().controlSize(.small) }
                Button { Task { await search() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("USB-Laufwerke neu suchen").disabled(searching)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            else if targets.isEmpty, !searching {
                Text("Kein USB-Laufwerk gefunden. Stick anschließen und neu suchen.").font(.callout).foregroundStyle(.secondary)
            }
            if let target {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Alles auf „\(target.title)“ (\(Self.size(target.bytes))) wird gelöscht.").font(.headline)
                        Text(tooSmall ? "Der USB-Stick ist zu klein für dieses Abbild." : "Das lässt sich nicht rückgängig machen. Interne Laufwerke sind ausgeschlossen.").font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .foregroundStyle(tooSmall ? .red : .orange)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            Text("Danach öffnet sich Terminal und fragt nach deinem Mac-Passwort. Der Stick wird zum Schluss vollständig geprüft und ausgeworfen. macOS kann ihn nicht lesen, das ist normal.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Löschen und schreiben", role: .destructive) {
                    guard let target, let hash = item.sha256, let bytes = item.bytes else { return }
                    dismiss()
                    Task { await studio.writeImage(file, name: "SystemRescue \(item.version)", bytes: bytes, sha256: hash, to: target) }
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(target == nil || tooSmall || searching || studio.busy || item.bytes == nil)
            }
        }
        .padding(24).frame(width: 540)
        .task { await search() }
    }
    private func search() async {
        searching = true; problem = nil
        defer { searching = false }
        do { targets = try await studio.imageTargets(excluding: file) } catch { targets = []; problem = error.localizedDescription }
        if target == nil { selected = targets.count == 1 ? targets[0].id : "" }
    }
}
