import AppKit
import StudioCore
import SwiftUI

/// Tab "Datenrettung" of "Werkstatt": reports from the rescue sticks of this location.
struct RescueList: View {
    @ObservedObject var store: WorkshopStore
    @ObservedObject var studio: StudioModel
    let query: String
    let createStick: () -> Void
    private struct Choice: Identifiable { let id = UUID(), ids: Set<String> }
    @State private var deleting: Choice?
    /// 0 = rescues, 1 = checks, 2 = stick and image
    @State private var part = 0
    @State private var showsErased = false
    /// Rescues whose details are open.
    @State private var expanded: Set<String> = []
    @State private var reporting: Workshop.Rescue?
    @State private var locking: Workshop.StickAccess?
    @State private var opening = ""
    @State private var problem: String?
    @State private var remote: Workshop.RescueMachine?
    /// Machine and order that is on its way.
    @State private var sending = ""
    @State private var ending: (machine: Workshop.RescueMachine, action: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FilterChips(options: [String(localized: "Rettungen"), String(localized: "Prüfungen"), String(localized: "Stick und Image")], selection: $part)
                Spacer()
                if part == 0, !store.rescues.isEmpty { manage }
            }.padding(.bottom, 4)
            if part == 2 { tools } else if part == 1 { RescueCheckList(store: store, query: query) } else { rescues }
        }
        .task { await store.watchRescues() }
        .sheet(item: $remote) { RemoteRescueSheet(store: store, machineID: $0.id) }
        .confirmationDialog(ending?.action == "restart" ? "Rettungs-Rechner neu starten?" : "Rettungs-Rechner ausschalten?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } })) {
            if let ending { Button(ending.action == "restart" ? "Neu starten" : "Ausschalten", role: .destructive) { send(ending.action, to: ending.machine) } }
        } message: { Text(ending?.machine.job?.running == true ? "Die laufende Rettung wird vorher angehalten und kann später fortgesetzt werden." : "Vorher wird alles gesichert.") }
        .sheet(item: $reporting) { r in
            ReportJobSheet(title: String(localized: "Kundenbericht zur Datenrettung"), subject: [r.disk, r.serial].filter { !$0.isEmpty }.joined(separator: " · "), job: ReportJob.remembered["rescue-" + r.id] ?? ReportJob(order: r.title)) { job in
                ReportJob.remembered["rescue-" + r.id] = job; DeviceReport.saveRescue(r, job: job)
            }
        }
        .sheet(item: $deleting) { RescueDeleteSheet(store: store, chosen: $0.ids) }
        .confirmationDialog("Rettungs-Stick sperren?", isPresented: Binding(get: { locking != nil }, set: { if !$0 { locking = nil } }), presenting: locking) { stick in
            Button("Sperren", role: .destructive) { Task { await store.lock(stick) } }
        } message: { _ in Text("Der Stick kann danach keine Berichte mehr senden. Retten geht damit weiter. Zum Entsperren den Stick neu erstellen.") }
        .alert("Hinweis", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") { problem = nil } } message: { Text(problem ?? "") }
    }

    /// Things that are needed now and then, out of the way of the list.
    private var manage: some View {
        Menu {
            Picker("An alte Kundendaten erinnern", selection: $store.reminderDays) {
                ForEach([14, 30, 60, 90], id: \.self) { Text("nach \($0) Tagen").tag($0) }
                Text("Nie").tag(0)
            }.pickerStyle(.menu)
            Divider()
            Button("Rettungen löschen …", systemImage: "trash") { deleting = Choice(ids: []) }
        } label: { Label("Verwalten", systemImage: "slider.horizontal.3") }.fixedSize()
    }
    /// From urgent to done: computers, what is still open, what is finished, and folded away what has been deleted.
    @ViewBuilder private var rescues: some View {
        if store.rescueMissing { missing } else {
            if !store.outdatedRescues.isEmpty { reminder }
            if !store.machines.isEmpty {
                heading("Verbundene Rettungs-Rechner", store.machines.count)
                ForEach(store.machines) { machineCard($0) }
            }
            let shown = store.rescues.filter { $0.matches(query) }
            if shown.isEmpty { store.rescues.isEmpty ? AnyView(intro) : AnyView(Text("Nichts gefunden.").foregroundStyle(.secondary).padding(20).frame(maxWidth: .infinity)) }
            group("Noch offen", shown.filter(\.isOpen))
            group("Fertig", shown.filter { !$0.isOpen && !$0.isErased })
            let erased = shown.filter(\.isErased)
            if !erased.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.15)) { showsErased.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.bold()).rotationEffect(.degrees(showsErased || !query.isEmpty ? 90 : 0))
                        Text("Daten schon gelöscht")
                        Text(verbatim: "\(erased.count)").foregroundStyle(.secondary)
                    }.font(.headline).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.top, 10)
                if showsErased || !query.isEmpty { list(erased) }
            }
        }
    }
    private func heading(_ title: LocalizedStringKey, _ count: Int) -> some View {
        HStack(spacing: 6) { Text(title); Text(verbatim: "\(count)").foregroundStyle(.secondary) }.font(.headline).padding(.top, 10)
    }
    @ViewBuilder private func group(_ title: LocalizedStringKey, _ rescues: [Workshop.Rescue]) -> some View {
        if !rescues.isEmpty { heading(title, rescues.count); list(rescues) }
    }
    /// One card for the whole group, a line per rescue.
    private func list(_ rescues: [Workshop.Rescue]) -> some View {
        VStack(spacing: 0) {
            ForEach(rescues) { r in
                if r.id != rescues.first?.id { Divider().padding(.leading, 54) }
                row(r)
            }
        }.card(radius: 12)
    }
    @ViewBuilder private var tools: some View {
        if store.rescueMissing { missing } else {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(String(localized: "Rettungs-Stick mit OSStudio Revive"), symbol: "lifepreserver")
                Text("Startet einen Intel-Mac oder PC direkt in das Rettungsprogramm. Berichte und Fernrettung laufen über OS Studio.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Rettungs-Stick erstellen …", systemImage: "externaldrive.badge.plus", action: createStick).buttonStyle(.borderedProminent).disabled(studio.busy || studio.loading || studio.scanning)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
            if !store.sticks.isEmpty { stickList }
        }
        Text("Image ohne OSStudio Revive").font(.headline).padding(.top, 6)
        RescueCard(studio: studio)
    }
    private var missing: some View {
        Label("Der Werkstatt-Server kennt die Datenrettung noch nicht. Dafür muss auf dem Server einmal das Update eingespielt werden.", systemImage: "server.rack")
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).card(radius: 12, tint: .orange)
    }
    /// Old customer data: delete or keep, never on its own.
    private var reminder: some View {
        let old = store.outdatedRescues
        return HStack(spacing: 12) {
            IconTile(symbol: "calendar.badge.clock", color: .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(old.count == 1 ? "1 Rettung ist älter als \(store.reminderDays) Tage" : "\(old.count) Rettungen sind älter als \(store.reminderDays) Tage").font(.headline)
                Text("Kundendaten sollten nicht länger als nötig liegen bleiben. Gelöscht wird erst, wenn du es bestätigst.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Noch 14 Tage behalten") { store.keep(old, days: 14) }
            Button("Ansehen und löschen …") { deleting = Choice(ids: Set(old.map(\.id))) }.buttonStyle(.borderedProminent)
        }.padding(12).card(radius: 12, tint: .orange)
    }

    private func assign(_ machine: Workshop.RescueMachine, taking: Bool) {
        guard sending.isEmpty else { return }
        sending = machine.id
        Task { problem = await store.assign(machine, taking: taking); sending = "" }
    }
    private func send(_ action: String, to machine: Workshop.RescueMachine) {
        guard sending.isEmpty else { return }
        sending = machine.id
        Task { problem = await store.order(action, to: machine); sending = "" }
    }
    /// A computer that was started from a stick; everything can be done from here if its screen or keyboard is broken.
    private func machineCard(_ m: Workshop.RescueMachine) -> some View {
        let running = m.job?.running == true, waiting = sending == m.id, task = running ? nil : m.task
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IconTile(symbol: "desktopcomputer.and.arrow.down", color: .green)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(verbatim: m.machine.isEmpty ? String(localized: "Rettungs-Rechner") : m.machine).font(.headline)
                        StatusBadge(text: running ? String(localized: "Rettet gerade") : task != nil ? String(localized: "Arbeitet gerade") : String(localized: "Bereit"), color: m.isBusy ? .blue : .green)
                        if m.isFree { StatusBadge(text: String(localized: "Noch keinem Standort zugeordnet"), color: .orange) }
                    }
                    Text(verbatim: [m.stickName, m.home.isEmpty ? "" : String(localized: "Stick von \(m.home)"), m.disks.map { "\($0.name) (\(Self.size(Double($0.bytes))))" }.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if waiting { ProgressView().controlSize(.small) }
                if running, m.isFree {
                    Button("Zu \(store.userName) zuordnen", systemImage: "mappin.and.ellipse") { assign(m, taking: true) }.buttonStyle(.borderedProminent).disabled(waiting)
                        .help("Danach sieht nur noch dein Standort diesen Rechner und kann ihn steuern")
                } else if running {
                    if let job = m.job, job.mode == "image", job.way > 1 { Button("Nächster Weg") { send("skip", to: m) }.disabled(waiting).help("Den aktuellen Weg überspringen und mit dem nächsten weitermachen") }
                    Button("Anhalten", systemImage: "pause.fill") { send("stop", to: m) }.disabled(waiting)
                } else {
                    Button(m.isFree ? "Zuordnen und retten …" : "Fern retten …", systemImage: "lifepreserver") { remote = m }.buttonStyle(.borderedProminent).disabled(waiting || task != nil)
                }
                Menu {
                    if m.isFree { Button("Zu \(store.userName) zuordnen") { assign(m, taking: true) } }
                    else {
                        Button("Neu starten …") { ending = (m, "restart") }
                        Button("Ausschalten …") { ending = (m, "poweroff") }
                        if !running { Divider(); Button("Zuordnung aufheben") { assign(m, taking: false) } }
                    }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().disabled(waiting)
            }
            if let job = m.job, running {
                HStack { StudioBar(value: job.progress); PercentText(value: job.progress * 100) }
                Text(verbatim: [m.isFree ? "" : job.title, job.way > 0 ? String(localized: "Weg \(job.way) von \(job.ways)") : "", job.step, job.speed > 1 ? Self.size(job.speed) + "/s" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            } else if let task {
                HStack { StudioBar(value: task.progress); PercentText(value: task.progress * 100) }
                Text(verbatim: [task.name, m.isFree ? "" : task.title, task.step].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            } else if let job = m.job {
                // The last result stays visible until the next rescue starts.
                Label { Text(verbatim: [m.isFree ? "" : job.title, job.step].filter { !$0.isEmpty }.joined(separator: ": ")) } icon: {
                    Image(systemName: job.state == "done" ? "checkmark.circle.fill" : job.state == "paused" ? "pause.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(job.state == "done" ? .green : job.state == "paused" ? .orange : .red)
                }.font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !m.facts.isEmpty { DisclosureGroup("Geräte-Steckbrief") { FactGrid(facts: m.facts.map { ($0[0], $0[1]) }).padding(.top, 6) }.font(.callout) }
        }
        .padding(12).card(radius: 12, tint: m.isBusy ? .blue : .green)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(String(localized: "So rettest du eine Festplatte"), symbol: "lifepreserver")
            Text("1. Rettungs-Stick erstellen. Er wird dabei gelöscht.")
            Text("2. Den Intel-Mac oder PC mit der kaputten Festplatte vom Stick starten. Am Mac dafür die Wahltaste (⌥) gedrückt halten.")
            Text("3. Eine leere Festplatte im Format ExFAT für die geretteten Daten anschließen und den Anweisungen folgen.")
            Text("Der Bericht erscheint hier von selbst, sobald der Rechner Internet hat.").foregroundStyle(.secondary)
            Text("Bildschirm oder Tastatur defekt? Der Rechner erscheint hier etwa eine Minute nach dem Start, und du steuerst die Rettung von diesem Mac aus.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Rettungs-Stick erstellen …", systemImage: "externaldrive.badge.plus", action: createStick).padding(.top, 4)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private static func size(_ bytes: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    private func row(_ r: Workshop.Rescue) -> some View {
        let silent = r.isSilent()
        let (text, color): (String, Color) = switch r.state {
        case "done": r.hasGaps ? (String(localized: "Fertig, mit Lücken"), .orange) : (String(localized: "Fertig"), .green)
        case "paused": (String(localized: "Angehalten"), .orange)
        case "failed": (String(localized: "Fehlgeschlagen"), .red)
        default: silent ? (String(localized: "Keine Verbindung"), .orange) : (String(localized: "Läuft"), .blue)
        }
        let open = expanded.contains(r.id), running = r.state == "running" && !silent
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { if open { expanded.remove(r.id) } else { expanded.insert(r.id) } } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: r.mode == "files" ? "folder" : "internaldrive", color: color)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(verbatim: r.title.isEmpty ? r.disk : r.title).font(.headline).lineLimit(1)
                                StatusBadge(text: text, color: color)
                                if r.isFree { StatusBadge(text: String(localized: "Noch keinem Standort zugeordnet"), color: .orange) }
                                if r.health == "bad" { StatusBadge(text: String(localized: "Festplatte defekt"), color: .red) }
                            }
                            Text(verbatim: [r.disk, r.rescuedBytes > 0 ? String(localized: "\(Self.size(r.rescuedBytes)) gerettet") : "", r.updated?.formatted(date: .abbreviated, time: .omitted) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(open ? "Einzelheiten ausblenden" : "Einzelheiten zeigen")
                if running { PercentText(value: r.progress * 100) }
                if r.state != "running", r.rescuedBytes > 0 {
                    Button(opening == r.id ? "Wird geöffnet …" : "Daten öffnen") { self.open(r) }.disabled(!opening.isEmpty)
                        .help("Die Festplatte mit den geretteten Daten muss an diesem Mac angeschlossen sein")
                }
                Menu {
                    if r.isFree { Button("Zu \(store.userName) zuordnen") { Task { await store.assign(r) } } }
                    if r.state != "running" { Button("Kundenbericht …") { reporting = r }; Divider() }
                    Button("Löschen …", role: .destructive) { deleting = Choice(ids: [r.id]) }.disabled(running)
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            if r.state == "running" { StudioBar(value: r.progress, color: silent ? .orange : .accentColor) }
            if silent { Text("Der Rettungs-Rechner hat sich seit einer Weile nicht gemeldet. Er ist aus oder ohne Internet.").font(.callout).padding(.leading, 42) }
            else if r.state == "failed", !open { Text(verbatim: r.message).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 42) }
            if open { details(r).padding(.leading, 42) }
        }
        .padding(12)
    }
    private func details(_ r: Workshop.Rescue) -> some View {
        let facts: [(String, String)] = [
            (String(localized: "Ergebnis"), r.message),
            (String(localized: "Nicht lesbar"), r.badBytes > 0 ? Self.size(r.badBytes) : ""),
            (String(localized: "Festplatte"), [r.disk, Self.size(r.diskBytes), r.serial].filter { !$0.isEmpty }.joined(separator: " · ")),
            (String(localized: "Zustand"), r.healthDetail),
            (String(localized: "Gerettet auf"), r.target),
            (String(localized: "Rechner"), r.machine),
            (String(localized: "Letzte Meldung"), r.updated?.formatted(date: .abbreviated, time: .shortened) ?? "")]
        return VStack(alignment: .leading, spacing: 10) {
            FactGrid(facts: facts)
            if r.state != "running" { Button("Kundenbericht …", systemImage: "doc.richtext") { reporting = r }.help("PDF für den Kunden mit Zustand der Festplatte, geretteter Menge und Lücken") }
        }
    }

    /// Opens the rescued files in Finder; a disk image is attached read-only first.
    private func open(_ r: Workshop.Rescue) {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        guard let folder = r.location(volumes: volumes) else {
            problem = String(localized: "Bitte die Festplatte „\(r.target)“ mit den geretteten Daten an diesen Mac anschließen."); return
        }
        let image = folder.appendingPathComponent("festplatte.dmg")
        guard r.mode == "image", FileManager.default.fileExists(atPath: image.path) else { NSWorkspace.shared.open(folder); return }
        opening = r.id
        Task {
            defer { opening = "" }
            let result = try? await Command().run("/usr/bin/hdiutil", ["attach", "-readonly", "-noverify", "-imagekey", "diskimage-class=CRawDiskImage", image.path], timeout: 180)
            let mounts = (result?.output ?? "").split(separator: "\n").compactMap { line in line.range(of: "/Volumes/").map { String(line[$0.lowerBound...]).trimmingCharacters(in: .whitespaces) } }
            if let result, result.status == 0, !mounts.isEmpty { for mount in mounts { NSWorkspace.shared.open(URL(fileURLWithPath: mount)) } }
            else {
                NSWorkspace.shared.activateFileViewerSelecting([image])
                problem = result?.status == 0
                    ? String(localized: "Das Abbild ist geöffnet, enthält aber kein direkt lesbares Volume. Ist es mit FileVault verschlüsselt, lässt es sich im Festplattendienstprogramm mit dem Passwort des Kunden entsperren.")
                    : String(localized: "macOS konnte das Abbild nicht öffnen. Es liegt im gezeigten Ordner.")
            }
        }
    }

    private var stickList: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.sticks) { stick in
                    HStack {
                        Image(systemName: "externaldrive").foregroundStyle(.secondary)
                        Text(verbatim: stick.label.isEmpty ? stick.username : stick.label)
                        if let date = stick.created { Text(date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Sperren …") { locking = stick }
                    }
                }
                Text("Jeder Stick hat einen eigenen Zugang und sieht nur seine eigenen Berichte und Aufträge. Ist ein Stick verloren gegangen, sperre ihn hier.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        } label: { Text("Rettungs-Sticks (\(store.sticks.count))").font(.headline) }
        .padding(12).card(radius: 12)
    }
}

/// Name and value side by side; empty values are left out.
struct FactGrid: View {
    let facts: [(String, String)]
    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(facts.filter { !$0.1.isEmpty }, id: \.0) { name, value in
                GridRow {
                    Text(verbatim: name).foregroundStyle(.secondary)
                    Text(verbatim: value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.callout)
    }
}

extension Workshop.Check.Kind {
    var name: String {
        switch self {
        case .test: String(localized: "Hardware-Test")
        case .profile: String(localized: "Geräte-Steckbrief")
        case .clone: String(localized: "Platte klonen")
        case .erase: String(localized: "Sicher löschen")
        case .virus: String(localized: "Virenscan")
        case .windows: String(localized: "Windows-Hilfe")
        case .stress: String(localized: "Belastungstest")
        case .restore: String(localized: "Daten zurückspielen")
        }
    }
    var symbol: String {
        switch self {
        case .test: "waveform.path.ecg"
        case .profile: "person.text.rectangle"
        case .clone: "square.on.square"
        case .erase: "eraser"
        case .virus: "checkmark.shield"
        case .windows: "macwindow"
        case .stress: "gauge.with.dots.needle.67percent"
        case .restore: "arrow.down.doc"
        }
    }
}

/// Reports of the stick's other tools, newest first.
struct RescueCheckList: View {
    @ObservedObject var store: WorkshopStore
    let query: String
    @State private var expanded: Set<String> = []
    @State private var reporting: Workshop.Check?
    @State private var deleting: Workshop.Check?

    var body: some View {
        let shown = store.checks.filter { $0.matches(query) }
        Group {
            if shown.isEmpty { store.checks.isEmpty ? AnyView(intro) : AnyView(Text("Nichts gefunden.").foregroundStyle(.secondary).padding(20).frame(maxWidth: .infinity)) }
            else {
                VStack(spacing: 0) {
                    ForEach(shown) { c in
                        if c.id != shown.first?.id { Divider().padding(.leading, 54) }
                        row(c)
                    }
                }.card(radius: 12)
            }
        }
        .sheet(item: $reporting) { c in
            ReportJobSheet(title: Self.reportTitle(c), subject: [c.machine, c.serial].filter { !$0.isEmpty }.joined(separator: " · "), job: ReportJob.remembered["check-" + c.id] ?? ReportJob(order: c.title)) { job in
                ReportJob.remembered["check-" + c.id] = job; DeviceReport.saveCheck(c, job: job)
            }
        }
        .confirmationDialog("Bericht löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { c in
            Button("Löschen", role: .destructive) { Task { await store.delete(c) } }
        } message: { c in Text(c.kind == .erase ? "Der Löschnachweis ist danach weg. Sichere ihn vorher als PDF." : "Das lässt sich nicht rückgängig machen.") }
    }
    static func reportTitle(_ c: Workshop.Check) -> String { c.provesErasure ? String(localized: "Löschnachweis") : c.kind.name }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(String(localized: "Prüfen und reparieren mit dem Rettungs-Stick"), symbol: "stethoscope")
            Text("Der Stick kann mehr als retten: Hardware testen, Festplatten klonen oder sicher löschen, nach Viren suchen, Windows reparieren und den Geräte-Steckbrief übernehmen.").fixedSize(horizontal: false, vertical: true)
            Text("Jeder Bericht erscheint hier von selbst und lässt sich als PDF sichern, auch als Löschnachweis.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).card()
    }
    static func color(_ level: String) -> Color { switch level { case "good": .green; case "warning": .orange; case "bad": .red; default: .gray } }
    static func word(_ level: String) -> String {
        switch level {
        case "good": String(localized: "In Ordnung")
        case "warning": String(localized: "Auffällig")
        case "bad": String(localized: "Fehler")
        default: String(localized: "Nicht geprüft")
        }
    }
    private func row(_ c: Workshop.Check) -> some View {
        let silent = c.isSilent(), running = c.state == "running" && !silent, open = expanded.contains(c.id)
        let text = switch c.state {
        case "done": c.level == "good" ? String(localized: "Fertig") : Self.word(c.level)
        case "failed": String(localized: "Fehlgeschlagen")
        case "stopped": String(localized: "Abgebrochen")
        default: silent ? String(localized: "Keine Verbindung") : String(localized: "Läuft")
        }
        let color = running ? Color.blue : Self.color(c.level)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { if open { expanded.remove(c.id) } else { expanded.insert(c.id) } } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: c.kind.symbol, color: color)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(verbatim: c.title.isEmpty ? c.machine : c.title).font(.headline).lineLimit(1)
                                StatusBadge(text: text, color: color)
                                if c.isFree { StatusBadge(text: String(localized: "Noch keinem Standort zugeordnet"), color: .orange) }
                            }
                            Text(verbatim: [c.kind.name, c.machine, c.updated?.formatted(date: .abbreviated, time: .omitted) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(open ? "Einzelheiten ausblenden" : "Einzelheiten zeigen")
                if running { PercentText(value: c.progress * 100) }
                if c.state != "running" { Button("Als PDF …") { reporting = c } }
                Menu {
                    if c.isFree { Button("Zu \(store.userName) zuordnen") { Task { await store.assign(c) } } }
                    Button("Löschen …", role: .destructive) { deleting = c }.disabled(running)
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            if running { StudioBar(value: c.progress, color: .accentColor) }
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if !c.message.isEmpty { Text(verbatim: c.message).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    ForEach(c.results, id: \.name) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            StatusBadge(text: Self.word(r.level), color: Self.color(r.level))
                            Text(verbatim: r.name).fontWeight(.medium)
                            Text(verbatim: r.detail).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.font(.callout)
                    }
                    FactGrid(facts: c.facts.map { ($0.name, $0.value) })
                }.padding(.leading, 42)
            }
        }.padding(12)
    }
}

/// Deletes earlier rescues: the reports, and the rescued data wherever its disk is connected.
struct RescueDeleteSheet: View {
    @ObservedObject var store: WorkshopStore
    @State var chosen: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var data = true
    @State private var asking = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        let list = store.rescues.filter { $0.state != "running" || $0.isSilent() }
        let places = Dictionary(uniqueKeysWithValues: list.map { ($0.id, store.place(of: $0)) })
        let picked = list.filter { chosen.contains($0.id) }
        let away = picked.filter { if case .away = places[$0.id] { return $0.rescuedBytes > 0 }; return false }.count
        VStack(alignment: .leading, spacing: 16) {
            Label("Rettungen löschen", systemImage: "trash").font(.title2.bold())
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(list) { r in
                        let on = chosen.contains(r.id)
                        Button { if on { chosen.remove(r.id) } else { chosen.insert(r.id) } } label: {
                            HStack(spacing: 10) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: r.title.isEmpty ? r.disk : r.title).font(.body.weight(.medium))
                                    Text(verbatim: [r.disk, r.rescuedBytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(r.rescuedBytes), countStyle: .file) : "", r.created?.formatted(date: .abbreviated, time: .omitted) ?? "", r.target.isEmpty ? "" : String(localized: "auf „\(r.target)“")].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                switch places[r.id] ?? .away {
                                case .mac: StatusBadge(text: String(localized: "An diesem Mac"), color: .green)
                                case .remote: StatusBadge(text: String(localized: "Am Rettungs-PC"), color: .blue)
                                case .away: StatusBadge(text: String(localized: "Nicht angeschlossen"), color: .orange)
                                }
                            }
                            .padding(10).contentShape(Rectangle())
                            .background(on ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(maxHeight: 320)
            Toggle("Auch die geretteten Daten löschen", isOn: $data)
            if data, away > 0 {
                Label("Bei \(away) ist die Festplatte nicht angeschlossen. Dort wird nur der Bericht gelöscht, die Daten bleiben auf der Festplatte.", systemImage: "externaldrive.badge.xmark")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(verbatim: problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(picked.count == list.count ? "Nichts auswählen" : "Alle auswählen") { chosen = picked.count == list.count ? [] : Set(list.map(\.id)) }
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Löschen (\(picked.count))", role: .destructive) { asking = true }.buttonStyle(.borderedProminent).tint(.red).disabled(picked.isEmpty)
            }
        }
        .disabled(working)
        .padding(24).frame(width: 560)
        .confirmationDialog("Endgültig löschen?", isPresented: $asking) {
            Button("Löschen", role: .destructive) {
                working = true; problem = nil
                Task { problem = await store.delete(picked, data: data); working = false; if problem == nil { dismiss() } }
            }
        } message: { Text(data ? "Berichte und gerettete Daten werden gelöscht. Das lässt sich nicht rückgängig machen." : "Gelöscht werden nur die Berichte. Die geretteten Daten auf der Festplatte bleiben erhalten.") }
    }
}

/// Create a rescue stick: load SystemRescue if needed, choose the stick, confirm the erase.
struct RescueStickSheet: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var store: WorkshopStore
    @ObservedObject private var system = RescueStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var target: ImageTarget?
    @State private var label = ""
    @State private var wifiName = ""
    @State private var wifiPassword = ""
    private var wifi: RescueStick.Wifi? { RescueStick.Wifi(name: wifiName, password: wifiPassword) }

    var body: some View {
        let file = system.file
        VStack(alignment: .leading, spacing: 16) {
            Label("Rettungs-Stick erstellen", systemImage: "lifepreserver").font(.title2.bold())
            Text("Der Stick startet einen Intel-Mac oder PC direkt in OSStudio Revive. Der Rechner erscheint danach in allen Standorten, bis ihn einer sich zuordnet.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let file {
                StickPicker(studio: studio, image: file, minimum: RescueStick.minimumBytes, target: $target)
                TextField("Name des Sticks", text: $label, prompt: Text("Name des Sticks, z. B. Stick Theke")).textFieldStyle(.roundedBorder)
                VStack(alignment: .leading, spacing: 8) {
                    Text("WLAN für die Fernrettung (freiwillig)").font(.headline)
                    HStack {
                        TextField("WLAN-Name", text: $wifiName, prompt: Text("WLAN-Name"))
                        SecureField("WLAN-Passwort", text: $wifiPassword, prompt: Text("WLAN-Passwort"))
                    }.textFieldStyle(.roundedBorder)
                    Text("Damit ist auch ein Rechner ohne Bildschirm oder Tastatur sofort online und du rettest von OS Studio aus. Das Passwort liegt lesbar auf dem Stick, am besten das Gäste-WLAN nehmen. Mit Netzwerkkabel ist es nicht nötig.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !wifiName.isEmpty || !wifiPassword.isEmpty, wifi == nil { Text("Bitte den WLAN-Namen und ein Passwort mit 8 bis 63 Zeichen eingeben.").font(.caption).foregroundStyle(.red) }
                }
                Text("Dauert je nach Stick 2 bis 15 Minuten. Zum Starten braucht der PC UEFI, das haben fast alle ab 2012. An Macs mit T2-Chip muss das Starten von USB erlaubt sein.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Zuerst wird SystemRescue \(system.item.version) geladen, die Grundlage des Sticks.").font(.callout)
                if system.downloading {
                    HStack { StudioBar(value: system.progress.map { $0 / 100 }, color: .orange); PercentText(value: system.progress) }
                    Text(system.phase).font(.caption).foregroundStyle(.secondary)
                }
                if let error = system.error { Text(error).font(.callout).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { if system.downloading { system.cancel() }; dismiss() }.keyboardShortcut(.cancelAction)
                if let file {
                    Button("Löschen und erstellen", role: .destructive) {
                        guard let target else { return }
                        let name = label.trimmingCharacters(in: .whitespaces)
                        dismiss()
                        Task { await studio.createRescueStick(system.item, file: file, target: target, label: name.isEmpty ? target.title : name, wifi: wifi, store: store) }
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(target == nil || (target?.bytes ?? 0) < RescueStick.minimumBytes || studio.busy || system.item.sha256 == nil || ((!wifiName.isEmpty || !wifiPassword.isEmpty) && wifi == nil))
                } else {
                    Button(system.canResume ? "Fortsetzen" : "Laden", systemImage: "arrow.down") { system.error = nil; Task { await system.start() } }
                        .buttonStyle(.borderedProminent).disabled(system.downloading)
                }
            }
        }
        .padding(24).frame(width: 540)
        .task { await system.load() }
    }
}

/// Starts a rescue on a computer whose screen or keyboard does not work.
struct RemoteRescueSheet: View {
    @ObservedObject var store: WorkshopStore
    let machineID: String
    @Environment(\.dismiss) private var dismiss
    @State private var source = ""
    @State private var target = ""
    @State private var mode = "image"
    @State private var title = ""
    @State private var resume = true
    @State private var groups: Set<String> = []
    @State private var password = ""
    @State private var sending = false
    /// The same names as in rettung_core.GROUPS.
    private let folders: [(id: String, name: String, symbol: String)] = [
        ("desktop", String(localized: "Schreibtisch"), "menubar.dock.rectangle"), ("documents", String(localized: "Dokumente"), "doc"), ("pictures", String(localized: "Bilder"), "photo"), ("movies", String(localized: "Filme"), "film"),
        ("music", String(localized: "Musik"), "music.note"), ("downloads", String(localized: "Downloads"), "arrow.down.circle"), ("mail", String(localized: "E-Mails"), "envelope")]
    @State private var problem: String?
    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        let machine = store.machines.first { $0.id == machineID }
        let disk = machine?.disks.first { $0.id == source }
        let targets = disk.map { machine?.targets(for: $0) ?? [] } ?? []
        let goal = targets.first { $0.id == target }
        VStack(alignment: .leading, spacing: 16) {
            let free = machine?.isFree == true
            Label("Fern retten", systemImage: "lifepreserver").font(.title2.bold())
            // Fixed height: a sheet that grows with the choices is cut off at the top.
            ScrollView { VStack(alignment: .leading, spacing: 16) {
            if let machine {
                Text("Die Rettung läuft auf „\(machine.machine)“. Du steuerst sie von hier aus, der Rechner braucht weder Bildschirm noch Tastatur.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if free {
                    Label("Diesen Rechner sehen noch alle Standorte. Mit dem Start gehört er zu \(store.userName), und nur ihr seht und steuert ihn.", systemImage: "mappin.and.ellipse")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                section("Kaputte Festplatte") {
                    if machine.disks.isEmpty { Text("Keine Festplatte gefunden. Bitte am Rettungs-Rechner anschließen und neu suchen.").foregroundStyle(.orange) }
                    ForEach(machine.disks) { d in
                        choice(d.name, [Self.size(d.bytes), d.usb ? "USB" : String(localized: "eingebaut"), d.kind, d.formats].filter { !$0.isEmpty }.joined(separator: " · "), on: d.id == source, badge: badge(d)) {
                            source = d.id; let fitting = machine.targets(for: d)
                            if !fitting.contains(where: { $0.id == target }) { target = fitting.count == 1 ? fitting[0].id : "" }
                            if !d.files { mode = "image" }
                        }.help(d.detail)
                    }
                    Text("Von dieser Festplatte wird nur gelesen.").font(.caption).foregroundStyle(.secondary)
                }
                if let disk {
                    section("Zielfestplatte (ExFAT)") {
                        if targets.isEmpty { Text("Bitte am Rettungs-Rechner eine Festplatte im Format ExFAT anschließen und neu suchen.").foregroundStyle(.orange) }
                        ForEach(targets) { t in choice(t.name, Self.size(t.bytes), on: t.id == target, badge: nil) { target = t.id } }
                    }
                    Picker("Was soll gerettet werden?", selection: $mode) {
                        Text("Ganze Festplatte").tag("image")
                        if disk.files { Text("Nur Dateien").tag("files"); Text("Bestimmte Ordner").tag("pick") }
                    }.pickerStyle(.segmented)
                    if mode == "pick" {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading, spacing: 8) {
                            ForEach(folders, id: \.id) { f in
                                Toggle(isOn: Binding(get: { groups.contains(f.id) }, set: { if $0 { groups.insert(f.id) } else { groups.remove(f.id) } })) { Label { Text(verbatim: f.name) } icon: { Image(systemName: f.symbol) } }
                            }
                        }
                        Text("Gerettet werden diese Ordner aller Benutzer. Andere Ordner wählst du direkt am Rettungs-Rechner aus.").font(.caption).foregroundStyle(.secondary)
                    }
                    if disk.locked == true {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Diese Festplatte ist verschlüsselt. Mit dem Passwort oder Wiederherstellungsschlüssel des Kunden lassen sich auch die Dateien retten.", systemImage: "lock.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                SecureField("Passwort oder Schlüssel", text: $password, prompt: Text("Passwort oder Schlüssel")).textFieldStyle(.roundedBorder).onSubmit { unlock(disk, on: machine) }
                                Button(free ? "Zuordnen und entsperren" : "Entsperren") { unlock(disk, on: machine) }.disabled(sending || password.isEmpty)
                            }
                            Text("Es wird verschlüsselt übertragen und nirgends gespeichert.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TextField("Auftragsnummer oder Name", text: $title, prompt: Text("Auftragsnummer oder Name")).textFieldStyle(.roundedBorder)
                    Toggle("Eine angefangene Rettung dieser Festplatte fortsetzen", isOn: $resume)
                }
            } else {
                Label("Der Rettungs-Rechner ist gerade nicht erreichbar. Er erscheint wieder, sobald er online ist.", systemImage: "wifi.slash").foregroundStyle(.orange)
            }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 2) }
            if let problem { Text(verbatim: problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let machine, !free { Button("Neu suchen", systemImage: "arrow.clockwise") { send("scan", [:], to: machine) }.disabled(sending) }
                if sending { ProgressView().controlSize(.small) }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(free ? "Zu \(store.userName) zuordnen und retten" : "Rettung starten") {
                    guard let machine, let disk, let goal else { return }
                    send("start", Workshop.RescueMachine.order(source: disk, target: goal, mode: mode == "pick" ? "files" : mode, title: title.trimmingCharacters(in: .whitespaces), resume: resume, groups: mode == "pick" ? groups.sorted() : []), to: machine)
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(sending || disk == nil || goal == nil || (mode == "pick" && groups.isEmpty) || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24).frame(width: 560, height: 620)
        .onChange(of: source) { _ in password = ""; problem = nil }
    }
    private func unlock(_ disk: Workshop.RescueMachine.Disk, on machine: Workshop.RescueMachine) {
        guard !sending, !password.isEmpty else { return }
        sending = true; problem = nil
        Task {
            if machine.isFree { problem = await store.assign(machine, taking: true) }
            if problem == nil { problem = await store.unlock(disk, password: password, on: machine) }
            if problem == nil { password = "" }
            sending = false
        }
    }
    private func send(_ action: String, _ data: [String: Any], to machine: Workshop.RescueMachine) {
        sending = true; problem = nil
        Task {
            if machine.isFree { problem = await store.assign(machine, taking: true) }
            if problem == nil { problem = await store.order(action, data, to: machine) }
            sending = false
            if problem == nil, action == "start" { dismiss() }
        }
    }
    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); content() }
    }
    private func badge(_ d: Workshop.RescueMachine.Disk) -> (String, Color)? {
        switch d.health {
        case "good": (String(localized: "In Ordnung"), .green)
        case "warning": (String(localized: "Auffällig"), .orange)
        case "bad": (String(localized: "Defekt"), .red)
        default: nil
        }
    }
    private func choice(_ name: String, _ detail: String, on: Bool, badge: (String, Color)?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) { Text(verbatim: name).font(.body.weight(.medium)); Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if let badge { StatusBadge(text: badge.0, color: badge.1) }
            }
            .padding(10).contentShape(Rectangle())
            .background(on ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }
}

/// Choice of a whole USB drive with the warning about what gets erased.
struct StickPicker: View {
    @ObservedObject var studio: StudioModel
    let image: URL
    let minimum: Int64
    @Binding var target: ImageTarget?
    @State private var targets: [ImageTarget] = []
    @State private var searching = true
    @State private var problem: String?
    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("USB-Laufwerk", selection: Binding(get: { target?.id ?? "" }, set: { id in target = targets.first { $0.id == id } })) {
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
                let tooSmall = target.bytes < minimum
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Alles auf „\(target.title)“ (\(Self.size(target.bytes))) wird gelöscht.").font(.headline)
                        Text(tooSmall ? "Der USB-Stick ist zu klein." : "Das lässt sich nicht rückgängig machen. Interne Laufwerke sind ausgeschlossen.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .foregroundStyle(tooSmall ? .red : .orange)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task { await search() }
    }
    private func search() async {
        searching = true; problem = nil
        defer { searching = false }
        do { targets = try await studio.imageTargets(excluding: image) } catch { targets = []; problem = error.localizedDescription }
        if target == nil || !targets.contains(where: { $0 == target }) { target = targets.count == 1 ? targets[0] : nil }
    }
}
