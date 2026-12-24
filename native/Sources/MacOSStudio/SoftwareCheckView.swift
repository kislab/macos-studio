import SwiftUI

/// "Software-Probleme" tab in Werkstatt: check the whole macOS of a customer's Mac connected by cable.
struct SoftwareCheckView: View {
    @StateObject private var store = SoftwareCheckStore()
    @State private var showReportSheet = false

    private static func color(_ level: String) -> Color {
        switch level { case "good": return .green; case "warn": return .orange; case "bad": return .red; default: return .secondary }
    }
    private static func badge(_ level: String) -> String {
        switch level { case "good": return String(localized: "In Ordnung"); case "warn": return String(localized: "Hinweis"); case "bad": return String(localized: "Problem"); default: return String(localized: "Info") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            intro
            if let report = store.report, store.phase == .done {
                result(report)
            } else {
                setup
            }
        }
        .onDisappear { store.stop() }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(String(localized: "Software-Probleme prüfen"), symbol: "stethoscope", color: .accentColor)
            Text("Prüft die komplette macOS-Installation eines Kundenmac, der per Kabel (Thunderbolt/USB) angeschlossen ist – von Festplatte, System und Leistung über Apps und Schadsoftware bis zu Sicherheit vor der Übergabe und Werbe-Spuren im Netzwerk. Es wird nur gelesen, nichts verändert, und nichts am Kundenmac installiert. Nur das Passwort des Kunden wird gebraucht. Das Ergebnis wird im Werkstatt-Konto am Auftrag gespeichert.")
                .foregroundStyle(.secondary).font(.callout)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            // transport picker
            Picker("Weg", selection: $store.transport) {
                ForEach(SoftwareCheckStore.Transport.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(store.phase == .running)
            Text(store.transport.hint).font(.caption).foregroundStyle(.secondary)

            // order number + addresses
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent(String(localized: "Auftragsnummer oder Name")) {
                    TextField("z. B. 4711", text: $store.title).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                }
                if store.transport != .manual {
                    LabeledContent(String(localized: "Kundenmac über das Kabel")) {
                        HStack {
                            TextField("z. B. 169.254.0.2", text: $store.peerHost).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                            if store.transport == .ssh {
                                Text(verbatim: "·").foregroundStyle(.secondary)
                                TextField("Benutzer", text: $store.peerUser).textFieldStyle(.roundedBorder).frame(maxWidth: 140)
                            }
                        }
                    }
                }
            }
            .padding(14).card()

            if store.phase == .idle {
                Button { store.start() } label: { Label("Prüfung vorbereiten", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                running
            }

            if case .failed(let message) = store.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
        }
    }

    @ViewBuilder private var running: some View {
        VStack(alignment: .leading, spacing: 12) {
            // the command the customer Mac runs
            VStack(alignment: .leading, spacing: 8) {
                StepTitle(number: 1, title: String(localized: "Befehl auf den Kundenmac bringen"))
                Text(verbatim: store.command.isEmpty ? "…" : store.command)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button { store.copyCommand() } label: { Label("Befehl kopieren", systemImage: "doc.on.doc") }
                    switch store.transport {
                    case .screenSharing:
                        Button { store.openScreenSharing() } label: { Label("Bildschirm des Kundenmac öffnen", systemImage: "display") }
                            .buttonStyle(.borderedProminent).disabled(store.peerHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    case .ssh:
                        Button { store.runOverSSH() } label: { Label("Über SSH ausführen", systemImage: "terminal") }
                            .buttonStyle(.borderedProminent).disabled(store.peerHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    case .manual:
                        Text("Am Kundenmac: Terminal öffnen, einfügen, Return – dann das Kundenpasswort.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(14).card()

            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(store.phase == .running ? "Die Prüfung läuft auf dem Kundenmac …" : "Warte auf das Ergebnis vom Kundenmac …").foregroundStyle(.secondary)
                Spacer()
                Button("Abbrechen", role: .cancel) { store.stop() }
            }.padding(.top, 2)
        }
    }

    private func result(_ report: SoftwareReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // verdict
                HStack(spacing: 10) {
                    Image(systemName: report.level == "good" ? "checkmark.seal.fill" : report.level == "bad" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(Self.color(report.level))
                    Text(report.level == "good" ? "Keine Probleme gefunden." : report.level == "bad" ? "Es wurden Probleme gefunden." : "Ein paar Hinweise – siehe unten.")
                        .font(.headline)
                    Spacer()
                    Button { showReportSheet = true } label: { Label("PDF für den Kunden …", systemImage: "doc.richtext") }
                    Button { store.phase = .idle; store.report = nil; store.stop() } label: { Label("Neue Prüfung", systemImage: "arrow.clockwise") }
                }.padding(14).card(tint: Self.color(report.level))

                if let note = store.saveNote {
                    Label(note, systemImage: store.savedId != nil ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.caption).foregroundStyle(store.savedId != nil ? .green : .orange)
                }

                // profile
                if !report.facts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(String(localized: "Steckbrief"), symbol: "desktopcomputer")
                        ForEach(report.facts.indices, id: \.self) { i in
                            if report.facts[i].count >= 2 {
                                HStack(alignment: .top) {
                                    Text(verbatim: report.facts[i][0]).foregroundStyle(.secondary).frame(width: 160, alignment: .leading)
                                    Text(verbatim: report.facts[i][1]); Spacer()
                                }.font(.callout)
                            }
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
                }

                // one card per group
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
                            }
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
                }
            }
        }
        .sheet(isPresented: $showReportSheet) {
            ReportJobSheet(title: String(localized: "PDF für den Kunden"),
                           subject: [report.machine, report.serial].filter { !$0.isEmpty }.joined(separator: " · "),
                           job: ReportJob(order: report.title)) { job in
                if let url = DeviceReport.saveSoftwareCheck(report, job: job) { store.attach(pdf: url) }
            }
        }
    }
}
