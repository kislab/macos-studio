// OSStudio Checkup Viewer – a native full-screen window in OS Studio's look, shown on the customer's Mac.
// Built by OS Studio (universal, Intel + Apple Silicon), downloaded by checkup.sh from osstudio.shop and started
// there. Nothing is compiled on the customer Mac. It shows the live state of the check by polling the workshop
// database with the record's one-time token – it never shows the findings (those stay with the workshop).
//
// Arguments: 1 = record id, 2 = one-time token. Quit with Esc or Cmd-Q, or the "Schließen" button when finished.

import AppKit
import SwiftUI

// MARK: - palette (OS Studio dark look)

enum Palette {
    static let bg = Color(red: 0x1c/255, green: 0x1c/255, blue: 0x1e/255)
    static let card = Color(red: 0x2c/255, green: 0x2c/255, blue: 0x2e/255)
    static let line = Color(red: 0x3a/255, green: 0x3a/255, blue: 0x3c/255)
    static let text = Color(red: 0xf2/255, green: 0xf2/255, blue: 0xf7/255)
    static let sub = Color(red: 0x98/255, green: 0x98/255, blue: 0x9f/255)
    static let accent = Color(red: 0x0a/255, green: 0x84/255, blue: 1)
    static let green = Color(red: 0x34/255, green: 0xc7/255, blue: 0x59/255)
}

// MARK: - state

enum Phase: Equatable { case connecting, waiting, running, done, ended, failed }

let MODULES: [Int: String] = [
    1: "Festplatte & Speicher", 2: "System & Updates", 3: "Leistung & Hardware",
    4: "Apps & Schadsoftware", 5: "Dienste & Logs", 6: "Sicherheit vor Übergabe", 7: "Netzwerk & Werbe-Spuren",
]

struct Record: Decodable { var state = ""; var tests = ""; var assigned = "" }

final class Model: ObservableObject {
    @Published var phase: Phase = .connecting
    @Published var modules: [String] = []
    @Published var assignedTo: String = ""       // workshop location name once a location has taken this Mac
    @Published var progress: Double = 0          // 0…1 for the loading bar while the check runs
    private let id: String, token: String
    private var timer: Timer?
    private var progTimer: Timer?
    private var misses = 0

    // The check has no per-step report, so the bar fills steadily toward ~95 % over ~100 s and jumps to 100 % when done.
    private func startProgress() {
        guard progTimer == nil else { return }
        progTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.progress < 0.95 { self.progress = min(0.95, self.progress + 0.01) }
        }
    }
    private func finishProgress() { progTimer?.invalidate(); progTimer = nil; progress = 1 }

    init(id: String, token: String) {
        self.id = id; self.token = token
        if id.isEmpty { phase = .waiting } else { tick(); timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() } }
    }

    private func tick() {
        guard var c = URLComponents(string: "https://werkstatt.kseitz.com/api/collections/software_checks/records/\(id)") else { return }
        c.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = c.url else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 12
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                if code == 404 {                       // record removed in the workshop
                    self.misses += 1
                    if self.misses >= 2, self.phase != .done, self.phase != .ended { self.phase = .ended }
                    return
                }
                self.misses = 0
                guard let data, let r = try? JSONDecoder().decode(Record.self, from: data) else { return }
                self.apply(r)
            }
        }.resume()
    }

    private func apply(_ r: Record) {
        assignedTo = r.assigned.trimmingCharacters(in: .whitespaces)
        switch r.state {
        case "waiting": if phase == .connecting || phase == .failed { phase = .waiting }
        case "running":
            modules = Self.names(r.tests)
            phase = .running
            startProgress()
        case "done": phase = .done; finishProgress()
        case "ended": phase = .ended; finishProgress(); timer?.invalidate(); timer = nil
        default: break
        }
    }

    static func names(_ tests: String) -> [String] {
        let t = tests.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.lowercased() == "all" { return (1...7).compactMap { MODULES[$0] } }
        return t.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)).flatMap { MODULES[$0] } }
    }
}

// MARK: - views

struct Logo: View {
    var size: CGFloat = 84
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25)
            .fill(LinearGradient(colors: [Palette.accent, Color(red: 0x5e/255, green: 0x5c/255, blue: 0xe6/255)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(Image(systemName: "stethoscope").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
    }
}

struct Shell<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 22) { content() }
            .frame(maxWidth: 620).multilineTextAlignment(.center)
            .padding(48)
    }
}

struct RootView: View {
    @ObservedObject var model: Model
    var onClose: () -> Void

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            switch model.phase {
            case .connecting:
                Shell {
                    Logo()
                    Text(verbatim: "OS Studio · Checkup").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
                    Text(verbatim: "Verbinde mit der Werkstatt …").font(.system(size: 17)).foregroundStyle(Palette.sub)
                    ProgressView().controlSize(.large).padding(.top, 4)
                }
            case .waiting:
                Shell {
                    Logo()
                    if model.assignedTo.isEmpty {
                        Text(verbatim: "Angemeldet bei der Werkstatt").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
                        Text(verbatim: "Dieser Mac ist angemeldet. Bitte dieses Fenster offen lassen – die Werkstatt startet die Prüfung gleich.")
                            .font(.system(size: 17)).foregroundStyle(Palette.sub)
                    } else {
                        Text(verbatim: "Zugewiesen zu \(model.assignedTo)").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
                        Text(verbatim: "Einen Moment bitte – die Prüfung wird gleich gestartet. Bitte dieses Fenster offen lassen.")
                            .font(.system(size: 17)).foregroundStyle(Palette.sub)
                    }
                    ProgressView().controlSize(.large).padding(.top, 4)
                }
            case .running:
                Shell {
                    Logo()
                    Text(verbatim: "Die Prüfung läuft …").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
                    Text(verbatim: "Die komplette macOS-Installation wird geprüft. Das dauert ein bis zwei Minuten. Es wird nur gelesen, nichts verändert.")
                        .font(.system(size: 16)).foregroundStyle(Palette.sub)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.modules, id: \.self) { m in
                            HStack(spacing: 10) {
                                Image(systemName: "circle.dotted").foregroundStyle(Palette.accent)
                                Text(m).font(.system(size: 15)).foregroundStyle(Palette.text)
                                Spacer()
                            }
                        }
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.line))
                    VStack(spacing: 7) {
                        ProgressView(value: model.progress)
                            .progressViewStyle(.linear)
                            .tint(Palette.accent)
                            .frame(maxWidth: 380)
                        Text(verbatim: "\(Int(model.progress * 100)) %").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.sub)
                    }.padding(.top, 2)
                }
            case .done:
                Shell {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 64)).foregroundStyle(Palette.green)
                    Text(verbatim: "Prüfung fertig").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
                    Text(verbatim: "Das Ergebnis liegt jetzt in der Werkstatt. Bitte dieses Fenster noch offen lassen, bis die Werkstatt die Sitzung beendet.")
                        .font(.system(size: 17)).foregroundStyle(Palette.sub)
                    ProgressView().controlSize(.large).padding(.top, 4)
                }
            case .ended:
                Shell {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Palette.green)
                    Text(verbatim: "Abgeschlossen – dieser Mac ist sauber").font(.system(size: 28, weight: .bold)).foregroundStyle(Palette.text)
                    Text(verbatim: "Es wurde nichts installiert und alle temporären Dateien sind entfernt. Du kannst dieses Fenster jetzt schließen.")
                        .font(.system(size: 17)).foregroundStyle(Palette.sub)
                    Button(action: onClose) {
                        Text(verbatim: "Schließen").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 26).padding(.vertical, 11)
                            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).padding(.top, 6)
                }
            case .failed:
                Shell {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 56)).foregroundStyle(.orange)
                    Text(verbatim: "Keine Verbindung zur Werkstatt").font(.system(size: 28, weight: .bold)).foregroundStyle(Palette.text)
                    Text(verbatim: "Bitte die Internetverbindung prüfen. Das Fenster kann geschlossen und der Befehl erneut ausgeführt werden.")
                        .font(.system(size: 17)).foregroundStyle(Palette.sub)
                    Button(action: onClose) {
                        Text(verbatim: "Schließen").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 26).padding(.vertical, 11)
                            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).padding(.top, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }
}

// MARK: - app bootstrap (loose binary – set up NSApplication by hand, full screen over the menu bar)

let args = CommandLine.arguments
let recordID = args.count > 1 ? args[1] : ""
let recordToken = args.count > 2 ? args[2] : ""

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let model = Model(id: recordID, token: recordToken)
let screen = NSScreen.main ?? NSScreen.screens.first!
let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1) // over the menu bar
window.isOpaque = true
window.backgroundColor = NSColor(red: 0x1c/255, green: 0x1c/255, blue: 0x1e/255, alpha: 1)
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
window.contentView = NSHostingView(rootView: RootView(model: model, onClose: { NSApp.terminate(nil) }))
window.setFrame(screen.frame, display: true)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
    if e.keyCode == 53 || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers?.lowercased() == "q") {
        NSApp.terminate(nil); return nil
    }
    return e
}
app.run()
