import StudioCore
import SwiftUI

/// "Software-Probleme" tab: check the whole macOS of a customer Mac over the internet, controlled centrally here.
/// The customer runs one short command and waits; the workshop assigns the Mac, picks the checks and starts them.
struct SoftwareCheckView: View {
    @StateObject private var store = SoftwareCheckStore()
    @State private var selected: [String: Set<Int>] = [:]
    @State private var order: [String: String] = [:]
    @State private var reportFor: Workshop.SoftwareCheck?
    @State private var logItem: SoftwareReport.Item?

    private static func color(_ level: String) -> Color {
        switch level { case "good": return .green; case "warn": return .orange; case "bad": return .red; default: return .secondary }
    }
    private static func badge(_ level: String) -> String {
        switch level { case "good": return String(localized: "In Ordnung"); case "warn": return String(localized: "Hinweis"); case "bad": return String(localized: "Problem"); default: return String(localized: "Info") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                intro
                if !store.connected {
                    notConnected
                } else {
                    commandCard
                    if store.needsUpdate { updateHint }
                    waitingSection
                    mineSection
                }
                if let message = store.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
            }
            .padding(.bottom, 8)
        }
        .task { await store.watch() }
        .sheet(item: $reportFor) { session in
            ReportJobSheet(title: String(localized: "PDF für den Kunden"),
                           subject: [session.machine, session.serial].filter { !$0.isEmpty }.joined(separator: " · "),
                           job: ReportJob(order: session.title)) { job in
                if let url = DeviceReport.saveSoftwareCheck(store.report(session), job: job) { store.attach(pdf: url, to: session) }
            }
        }
        .sheet(item: $logItem) { item in LogSheet(item: item) }
    }

    // MARK: Header & hints

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(String(localized: "Software-Probleme prüfen"), symbol: "stethoscope", color: .accentColor)
            Text("Prüft die komplette macOS-Installation eines Kundenmac – von Festplatte, System und Leistung über Apps und Schadsoftware bis zu Sicherheit vor der Übergabe und Werbe-Spuren. Der Kunde führt einen kurzen Befehl aus, der Mac meldet sich hier an und wartet. Du weist ihn deinem Standort zu, wählst die Prüfungen und startest. Es wird nur gelesen, nichts installiert; nur das Passwort des Kunden wird gebraucht.")
                .foregroundStyle(.secondary).font(.callout)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var notConnected: some View {
        Label("Melde dich zuerst im Tab „Werkstatt“ mit deinem Standort an – dann erscheinen hier die wartenden Macs.",
              systemImage: "person.crop.circle.badge.questionmark")
            .font(.callout).foregroundStyle(.secondary)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private var updateHint: some View {
        Label("Dieser Server kennt die Software-Prüfung noch nicht. Bitte zuerst das Server-Update einspielen.",
              systemImage: "arrow.down.circle")
            .font(.callout).foregroundStyle(.orange)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    // MARK: The command for the customer

    private var commandCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(String(localized: "Befehl für den Kunden"), symbol: "terminal", color: .accentColor)
            Text("Der Kunde öffnet auf seinem Mac das Terminal, fügt diesen Befehl ein und drückt Return. Der Mac erscheint danach unten unter „Wartende Macs“.")
                .font(.callout).foregroundStyle(.secondary)
            Text(verbatim: store.command)
                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            Button { store.put() } label: { Label("Befehl kopieren", systemImage: "doc.on.doc") }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    // MARK: Waiting Macs (visible to every location)

    @ViewBuilder private var waitingSection: some View {
        if !store.waiting.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(String(localized: "Wartende Macs"), count: store.waiting.count)
                ForEach(store.waiting) { session in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "laptopcomputer").foregroundStyle(.secondary).font(.title3).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: session.machine.isEmpty ? String(localized: "Mac") : session.machine).font(.callout.weight(.semibold))
                            Text(verbatim: profile(session)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if session.isDone { statusChip(session) }
                        if !session.isDone {
                            Button { Task { await store.assign(session) } } label: { Label("Zu \(store.userName) zuordnen", systemImage: "mappin.and.ellipse") }
                                .buttonStyle(.borderedProminent).disabled(store.busy)
                        }
                        Button(role: .destructive) { Task { await store.delete(session) } } label: { Image(systemName: "trash") }
                            .help(Text("Entfernen")).disabled(store.busy)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
                }
            }
        }
    }

    // MARK: This location's checks

    @ViewBuilder private var mineSection: some View {
        if store.mine.isEmpty {
            if store.waiting.isEmpty {
                Label("Noch kein Mac angemeldet. Sobald ein Kunde den Befehl ausführt, erscheint sein Mac hier.", systemImage: "clock")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(String(localized: "Meine Prüfungen"), count: store.mine.count)
                ForEach(store.mine) { session in mineCard(session) }
            }
        }
    }

    @ViewBuilder private func mineCard(_ session: Workshop.SoftwareCheck) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // header: machine + status
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: [session.title, session.machine].first { !$0.isEmpty } ?? String(localized: "Mac")).font(.headline)
                    Text(verbatim: profile(session)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                statusChip(session)
            }

            if session.isWaiting {
                setup(session)
            } else if session.isRunning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Die Prüfung läuft auf dem Kundenmac …").foregroundStyle(.secondary)
                    Spacer()
                    Button("Beenden", role: .cancel) { Task { await store.end(session) } }.disabled(store.busy)
                }
            } else {
                result(session)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card(tint: session.isDone ? Self.color(session.level) : .secondary)
    }

    // ---- not yet started: pick checks and go

    private func setup(_ session: Workshop.SoftwareCheck) -> some View {
        let sel = selection(session.id)
        return VStack(alignment: .leading, spacing: 12) {
            LabeledContent(String(localized: "Auftragsnummer oder Name (optional)")) {
                TextField("z. B. 4711", text: Binding(get: { order[session.id] ?? "" }, set: { order[session.id] = $0 }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            HStack {
                StepTitle(number: 1, title: String(localized: "Was soll geprüft werden?"))
                Spacer()
                Button(sel.count == SoftwareCheckStore.modules.count ? "Nichts" : "Alles") {
                    selected[session.id] = sel.count == SoftwareCheckStore.modules.count ? [] : Set(SoftwareCheckStore.modules.map(\.id))
                }.font(.caption)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(SoftwareCheckStore.modules) { module in
                    Toggle(isOn: Binding(get: { selection(session.id).contains(module.id) }, set: { _ in toggle(session.id, module.id) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: module.name).font(.callout.weight(.semibold))
                            Text(verbatim: module.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.toggleStyle(.checkbox)
                }
            }
            .padding(12).card()

            HStack {
                Button { Task { await store.start(session, tests: selection(session.id), title: order[session.id] ?? "") } } label: {
                    Label("Diagnose starten", systemImage: "play.fill")
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(store.busy || selection(session.id).isEmpty)
                Button("Zuordnung aufheben") { Task { await store.unassign(session) } }.disabled(store.busy)
                Spacer()
                Button(role: .destructive) { Task { await store.delete(session) } } label: { Label("Entfernen", systemImage: "trash") }.disabled(store.busy)
            }
        }
    }

    // ---- finished: the finding

    private func result(_ session: Workshop.SoftwareCheck) -> some View {
        let report = store.report(session)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: report.level == "good" ? "checkmark.seal.fill" : report.level == "bad" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(Self.color(report.level))
                Text(report.level == "good" ? "Keine Probleme gefunden." : report.level == "bad" ? "Es wurden Probleme gefunden." : "Ein paar Hinweise – siehe unten.")
                    .font(.headline)
                Spacer()
                Button { reportFor = session } label: { Label("PDF für den Kunden …", systemImage: "doc.richtext") }
            }

            if !report.facts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.facts.indices, id: \.self) { i in
                        if report.facts[i].count >= 2 {
                            HStack(alignment: .top) {
                                Text(verbatim: report.facts[i][0]).foregroundStyle(.secondary).frame(width: 160, alignment: .leading)
                                Text(verbatim: report.facts[i][1]); Spacer()
                            }.font(.callout)
                        }
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
            }

            ForEach(report.groups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(report.items.filter { $0.group == group }) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Circle().fill(Self.color(item.level)).frame(width: 9, height: 9).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.name).font(.callout.weight(.semibold))
                                Text(verbatim: item.text).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Self.badge(item.level)).font(.caption2.weight(.bold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Self.color(item.level).opacity(0.15), in: Capsule())
                                .foregroundStyle(Self.color(item.level))
                            if !item.log.isEmpty {
                                Button { logItem = item } label: { Image(systemName: "doc.plaintext") }
                                    .buttonStyle(.borderless).help(Text("Genaue Logs zu diesem Test anzeigen"))
                            }
                        }
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
            }

            HStack {
                if session.isEnded {
                    Label("Freigegeben – der Mac kann zurück", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout.weight(.semibold))
                } else {
                    Button { Task { await store.end(session) } } label: { Label("Beenden (Mac freigeben)", systemImage: "checkmark.circle") }
                        .buttonStyle(.borderedProminent).disabled(store.busy)
                }
                Button("Entfernen", role: .destructive) { Task { await store.delete(session) } }.disabled(store.busy)
            }
        }
    }

    // MARK: small pieces

    private func sectionTitle(_ text: String, count: Int) -> some View {
        HStack {
            Text(text).font(.headline)
            Text(verbatim: "\(count)").font(.caption.weight(.bold))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.secondary.opacity(0.15), in: Capsule()).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func statusChip(_ session: Workshop.SoftwareCheck) -> some View {
        let (text, color): (String, Color) = session.isWaiting ? (String(localized: "Bereit zum Start"), .accentColor)
            : session.isRunning ? (String(localized: "Läuft …"), .orange)
            : session.isEnded ? (String(localized: "Freigegeben"), .green)
            : (Self.badge(session.level), Self.color(session.level))
        return Text(text).font(.caption.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
    }

    private func profile(_ session: Workshop.SoftwareCheck) -> String {
        [session.serial, session.macos].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func selection(_ id: String) -> Set<Int> { selected[id] ?? Set(SoftwareCheckStore.modules.map(\.id)) }
    private func toggle(_ id: String, _ module: Int) {
        var s = selection(id); if s.contains(module) { s.remove(module) } else { s.insert(module) }; selected[id] = s
    }
}

/// Technician view of one test's raw output ("genaue Logs auf Knopfdruck"). Read-only, scrollable, copyable.
private struct LogSheet: View {
    let item: SoftwareReport.Item
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name).font(.headline)
                    Text(verbatim: item.group).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.log, forType: .string)
                } label: { Label("Kopieren", systemImage: "doc.on.doc") }
            }
            ScrollView {
                Text(verbatim: item.log.isEmpty ? "—" : item.log)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
            .frame(minHeight: 260)
            HStack { Spacer(); Button("Schließen") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16).frame(width: 640, height: 470)
    }
}
