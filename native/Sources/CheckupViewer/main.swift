// OSStudio Checkup Viewer – a tiny native full-screen window shown on the customer's Mac.
// It is built by OS Studio (universal, Intel + Apple Silicon) and sent over the cable, then started by checkup.sh.
// Nothing is compiled on the customer Mac. It shows a waiting screen in OS Studio's look and, as soon as the
// report file is written, turns into the finished report. Read-only: it only displays.
//
// Arguments: 1 = path to report.json (may not exist yet), 2 = title (order number / name).
// Quit with Esc or Cmd-Q.

import AppKit
import SwiftUI

// MARK: - data

struct Report: Decodable {
    var title = ""
    var machine = ""
    var macos = ""
    var started = ""
    var level = "info"
    var facts: [[String]] = []
    var results: [[String]] = []
    struct Item: Identifiable { let id = UUID(); let group: String; let level: String; let name: String; let text: String }
    var items: [Item] { results.compactMap { $0.count >= 4 ? Item(group: $0[0], level: $0[1], name: $0[2], text: $0[3]) : nil } }
    var groups: [String] { var seen = Set<String>(); return items.map(\.group).filter { seen.insert($0).inserted } }
}

enum Palette {
    static let bg = Color(red: 0x1c/255, green: 0x1c/255, blue: 0x1e/255)
    static let card = Color(red: 0x2c/255, green: 0x2c/255, blue: 0x2e/255)
    static let line = Color(red: 0x3a/255, green: 0x3a/255, blue: 0x3c/255)
    static let text = Color(red: 0xf2/255, green: 0xf2/255, blue: 0xf7/255)
    static let sub = Color(red: 0x98/255, green: 0x98/255, blue: 0x9f/255)
    static func level(_ l: String) -> Color {
        switch l {
        case "good": return Color(red: 0x34/255, green: 0xc7/255, blue: 0x59/255)
        case "warn": return Color(red: 0xff/255, green: 0x9f/255, blue: 0x0a/255)
        case "bad":  return Color(red: 0xff/255, green: 0x45/255, blue: 0x3a/255)
        default:     return Color(red: 0x8e/255, green: 0x8e/255, blue: 0x93/255)
        }
    }
    static func badge(_ l: String) -> String {
        switch l { case "good": return "In Ordnung"; case "warn": return "Hinweis"; case "bad": return "Problem"; default: return "Info" }
    }
}

final class Model: ObservableObject {
    @Published var report: Report?
    let path: String
    private var timer: Timer?
    init(path: String) {
        self.path = path
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.load() }
    }
    private func load() {
        guard report == nil, let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let r = try? JSONDecoder().decode(Report.self, from: data) else { return }
        report = r
        timer?.invalidate(); timer = nil
    }
}

// MARK: - views

struct Logo: View {
    var size: CGFloat = 76
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25)
            .fill(LinearGradient(colors: [Color(red: 0x0a/255, green: 0x84/255, blue: 1), Color(red: 0x5e/255, green: 0x5c/255, blue: 0xe6/255)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(Image(systemName: "stethoscope").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
    }
}

struct WaitingView: View {
    var body: some View {
        VStack(spacing: 24) {
            Logo(size: 84)
            Text("macOS wird vom Support geprüft").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.text)
            Text("Einen Moment bitte – die komplette Software wird auf Probleme getestet. Es wird nur gelesen, nichts verändert.")
                .font(.system(size: 17)).foregroundStyle(Palette.sub).multilineTextAlignment(.center).frame(maxWidth: 540)
            ProgressView().controlSize(.large).padding(.top, 6)
        }
    }
}

struct ReportView: View {
    let r: Report
    private var verdict: String {
        switch r.level { case "good": return "Keine Probleme gefunden."; case "bad": return "Es wurden Probleme gefunden."; default: return "Ein paar Hinweise – siehe unten." }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    Logo()
                    VStack(alignment: .leading, spacing: 3) {
                        Text("OSStudio Checkup").font(.system(size: 26, weight: .bold)).foregroundStyle(Palette.text)
                        Text("Software-Prüfung der kompletten macOS-Installation").foregroundStyle(Palette.sub)
                    }
                    Spacer()
                }.padding(.bottom, 4)

                HStack(spacing: 10) {
                    Image(systemName: r.level == "good" ? "checkmark.seal.fill" : r.level == "bad" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    Text(verdict).font(.system(size: 17, weight: .semibold))
                }
                .foregroundStyle(Palette.level(r.level))
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.level(r.level).opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.level(r.level).opacity(0.35)))

                if !r.facts.isEmpty {
                    card(title: "Steckbrief") {
                        ForEach(r.facts.indices, id: \.self) { i in
                            if r.facts[i].count >= 2 {
                                HStack(alignment: .top) {
                                    Text(r.facts[i][0]).foregroundStyle(Palette.sub).frame(width: 180, alignment: .leading)
                                    Text(r.facts[i][1]).foregroundStyle(Palette.text); Spacer()
                                }.font(.system(size: 15))
                            }
                        }
                    }
                }

                ForEach(r.groups, id: \.self) { group in
                    card(title: group) {
                        ForEach(r.items.filter { $0.group == group }) { it in
                            HStack(alignment: .top, spacing: 11) {
                                Circle().fill(Palette.level(it.level)).frame(width: 9, height: 9).padding(.top, 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(it.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                                    Text(it.text).font(.system(size: 14)).foregroundStyle(Palette.sub)
                                }
                                Spacer()
                                Text(Palette.badge(it.level)).font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 9).padding(.vertical, 3)
                                    .background(Palette.level(it.level).opacity(0.18), in: Capsule())
                                    .foregroundStyle(Palette.level(it.level))
                            }.padding(.vertical, 5)
                        }
                    }
                }

                Text("Erstellt am \(r.started) · nur gelesen, es wurde nichts verändert · Esc zum Schließen")
                    .font(.system(size: 12)).foregroundStyle(Palette.sub.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .center).padding(.top, 18)
            }
            .padding(.vertical, 44).frame(maxWidth: 900).frame(maxWidth: .infinity)
        }
    }
    @ViewBuilder private func card<C: View>(title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 13, weight: .semibold)).tracking(0.4).foregroundStyle(Palette.sub)
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.line))
    }
}

struct RootView: View {
    @ObservedObject var model: Model
    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            if let r = model.report { ReportView(r: r) } else { WaitingView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }
}

// MARK: - app bootstrap (no .app bundle; set up NSApplication by hand)

let args = CommandLine.arguments
let reportPath = args.count > 1 ? args[1] : ""
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let model = Model(path: reportPath)
let screen = NSScreen.main ?? NSScreen.screens.first!
let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1) // over the menu bar
window.isOpaque = true
window.backgroundColor = NSColor(red: 0x1c/255, green: 0x1c/255, blue: 0x1e/255, alpha: 1)
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
window.contentView = NSHostingView(rootView: RootView(model: model))
window.setFrame(screen.frame, display: true)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

// Esc or Cmd-Q closes it (there is no menu on a loose binary).
NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
    if e.keyCode == 53 || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers?.lowercased() == "q") {
        NSApp.terminate(nil); return nil
    }
    return e
}
app.run()
