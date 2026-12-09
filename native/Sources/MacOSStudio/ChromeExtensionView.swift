import AppKit
import SwiftUI
import UniformTypeIdentifiers
import StudioCore

/// Self-made Chrome extensions bundled with the app: put them into a lasting folder, refresh it after updates,
/// export as ZIP and walk through loading them in Chrome.
@MainActor final class ChromeExtensionStore: ObservableObject {
    static let shared = ChromeExtensionStore()
    let extensions: [ChromeExtension]
    @Published private(set) var targets: [String: URL] = [:]
    @Published var message: String?
    /// Bumped after installing, so the installed-version labels re-read the folders.
    @Published private(set) var revision = 0

    init() {
        let directory = Bundle.module.url(forResource: "ChromeExtensions", withExtension: nil)
        extensions = directory.map(ChromeExtension.all(in:)) ?? []
        for ext in extensions {
            if let path = UserDefaults.standard.string(forKey: Self.key(ext)) { targets[ext.name] = URL(fileURLWithPath: path) }
        }
    }

    private static func key(_ ext: ChromeExtension) -> String { "chromeExtensionFolder." + ext.name }

    static var chromeURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") }

    func defaultTarget(_ ext: ChromeExtension) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chrome-Erweiterungen").appendingPathComponent(ext.name)
    }
    func target(_ ext: ChromeExtension) -> URL { targets[ext.name] ?? defaultTarget(ext) }
    func installedVersion(_ ext: ChromeExtension) -> String? { _ = revision; return ext.installedVersion(at: target(ext)) }
    /// Extensions whose folder holds an older version: an OS Studio update brought a new one.
    var outdated: [ChromeExtension] { _ = revision; return extensions.filter { $0.isNewer(than: target($0)) } }

    /// Versions whose update notice was already looked at ("Neu" disappears after opening the page once).
    @Published private(set) var seen: [String: String] = UserDefaults.standard.dictionary(forKey: "chromeExtensionUpdateSeen") as? [String: String] ?? [:]
    /// Updates nobody has looked at yet: these get the "Neu" badge in the dock and on the overview.
    var unseenUpdates: [ChromeExtension] { outdated.filter { seen[$0.name] != $0.version } }
    func markUpdatesSeen() {
        let fresh = unseenUpdates
        guard !fresh.isEmpty else { return }
        for ext in fresh { seen[ext.name] = ext.version }
        UserDefaults.standard.set(seen, forKey: "chromeExtensionUpdateSeen")
    }

    func install(_ ext: ChromeExtension, to url: URL? = nil) {
        let destination = url ?? target(ext)
        do {
            try ext.install(to: destination)
            targets[ext.name] = destination
            UserDefaults.standard.set(destination.path, forKey: Self.key(ext))
            revision += 1
        } catch {
            message = error.localizedDescription
        }
    }

    func chooseFolder(_ ext: ChromeExtension) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Hier ablegen")
        panel.message = String(localized: "Ordner für „\(ext.name)“ wählen. Chrome lädt die Erweiterung später von hier – den Ordner danach nicht löschen oder verschieben.")
        panel.directoryURL = target(ext).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A chosen non-empty folder gets its own subfolder, so nothing else in it is touched.
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }) ?? []
        let destination = contents.isEmpty || ext.installedVersion(at: url) != nil ? url : url.appendingPathComponent(ext.name)
        install(ext, to: destination)
    }

    func reveal(_ ext: ChromeExtension) {
        NSWorkspace.shared.activateFileViewerSelecting([target(ext)])
    }

    func exportZip(_ ext: ChromeExtension) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ext.folder.lastPathComponent + "-" + ext.version + ".zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ext.exportZip(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = String(localized: "Die ZIP-Datei konnte nicht gespeichert werden: ") + error.localizedDescription
        }
    }

    /// Chrome does not accept chrome:// links from other apps, so the address goes to the clipboard and Chrome opens.
    func openChrome() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("chrome://extensions", forType: .string)
        guard let chrome = Self.chromeURL else {
            message = String(localized: "Google Chrome ist auf diesem Mac nicht installiert.")
            return
        }
        NSWorkspace.shared.openApplication(at: chrome, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct ChromeExtensionView: View {
    @ObservedObject var store: ChromeExtensionStore
    private let colors: [Color] = [.blue, .orange, .purple, .teal, .pink]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(store.extensions.count == 1 ? String(localized: "1 Erweiterung") : String(localized: "\(store.extensions.count) Erweiterungen"))
                    .font(.headline)
                Spacer()
                if ChromeExtensionStore.chromeURL == nil {
                    Text("Google Chrome ist nicht installiert.").font(.caption).foregroundStyle(.secondary)
                }
                Button("Chrome öffnen", systemImage: "globe") { store.openChrome() }
                    .buttonStyle(.borderedProminent).disabled(ChromeExtensionStore.chromeURL == nil)
                    .help("Öffnet Chrome und kopiert chrome://extensions in die Zwischenablage.")
            }
            if store.extensions.isEmpty {
                Text("Keine Erweiterungen in dieser Version enthalten.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 14)], spacing: 14) {
                ForEach(Array(store.extensions.enumerated()), id: \.element.name) { index, ext in
                    extensionCard(ext, color: colors[index % colors.count])
                }
            }
            guide
        }
        .onAppear { store.markUpdatesSeen() }
        .alert("Hinweis", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private func extensionCard(_ ext: ChromeExtension, color: Color) -> some View {
        let installed = store.installedVersion(ext)
        let outdated = ext.isNewer(than: store.target(ext))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                IconTile(symbol: "puzzlepiece.extension.fill", color: color, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ext.name).font(.title3.weight(.semibold))
                    if !ext.summary.isEmpty { Text(ext.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                StatusBadge(text: "v\(ext.version)", color: .blue)
                if outdated, let installed {
                    StatusBadge(text: String(localized: "Im Ordner: \(installed) – bitte aktualisieren"), color: .orange)
                } else if installed != nil {
                    StatusBadge(text: String(localized: "Im Ordner bereit"), color: .green)
                } else {
                    StatusBadge(text: String(localized: "Noch nicht angelegt"), color: .secondary)
                }
            }
            if !ext.whatsNew.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label(outdated ? String(localized: "Update verfügbar – neu in \(ext.version)") : String(localized: "Neu in \(ext.version)"),
                          systemImage: outdated ? "sparkles" : "info.circle")
                        .font(.callout.weight(.semibold)).foregroundStyle(outdated ? .orange : .secondary)
                    Text(verbatim: ext.whatsNew).font(.callout).foregroundStyle(outdated ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background((outdated ? Color.orange : Color.secondary).opacity(outdated ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(store.target(ext).path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            Spacer(minLength: 0)
            HStack {
                Button(installed == nil ? "Ordner anlegen" : outdated ? "Ordner aktualisieren" : "Erneut kopieren",
                       systemImage: installed == nil ? "folder.badge.plus" : "arrow.triangle.2.circlepath") { store.install(ext) }
                    .buttonStyle(.borderedProminent)
                Menu {
                    Button("Anderen Ordner …") { store.chooseFolder(ext) }
                    if installed != nil { Button("Im Finder zeigen") { store.reveal(ext) } }
                    Button("Als ZIP exportieren …") { store.exportZip(ext) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Weitere Aktionen")
                Spacer()
                if installed != nil {
                    Button { store.reveal(ext) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Im Finder zeigen")
                }
            }
            if outdated {
                Label("Nach dem Aktualisieren in Chrome unter chrome://extensions beim Eintrag auf ↻ (Neu laden) klicken. Gespeicherte Einstellungen bleiben erhalten.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(tint: outdated ? .orange : nil)
    }

    private var guide: some View {
        let steps = [
            String(localized: "Bei der gewünschten Erweiterung auf **Ordner anlegen** klicken. Den Ordner danach nicht löschen oder verschieben – Chrome lädt die Erweiterung von dort."),
            String(localized: "**Chrome öffnen** klicken. Die Adresse `chrome://extensions` ist schon kopiert: in die Adresszeile einfügen (⌘V) und Return drücken."),
            String(localized: "Oben rechts den **Entwicklermodus** einschalten."),
            String(localized: "**Entpackte Erweiterung laden** klicken und den Ordner aus Schritt 1 wählen (**Im Finder zeigen** verrät, wo er liegt)."),
            String(localized: "Über das Puzzle-Symbol rechts neben der Adresszeile die Erweiterung **anheften**. Für jede weitere Erweiterung die Schritte 1 und 4 wiederholen.")]
        return VStack(alignment: .leading, spacing: 14) {
            CardTitle(String(localized: "So installierst du eine Erweiterung in Chrome"), symbol: "list.number")
            HStack(alignment: .top, spacing: 0) {
                ForEach(steps.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 0) {
                            Text(verbatim: "\(index + 1)").font(.callout.bold()).foregroundStyle(.white)
                                .frame(width: 28, height: 28).background(Color.accentColor, in: Circle())
                            if index < steps.count - 1 {
                                Rectangle().fill(Color.accentColor.opacity(0.3)).frame(height: 2)
                            }
                        }
                        Text(.init(steps[index])).font(.callout).fixedSize(horizontal: false, vertical: true).padding(.trailing, 12)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Text("**Updates:** Bringt ein OS-Studio-Update eine neue Version mit, hier **Ordner aktualisieren** klicken und in `chrome://extensions` beim Eintrag auf ↻ klicken. Chrome kann beim Start auf Erweiterungen im Entwicklermodus hinweisen – das ist bei selbst geladenen Erweiterungen normal.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
