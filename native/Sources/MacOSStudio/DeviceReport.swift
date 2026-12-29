import AppKit
import SwiftUI
import StudioCore
import UniformTypeIdentifiers

/// One-page A4 PDF about an iPhone/iPad for the customer: device facts, Find My, work done (from the history),
/// plus space for notes and a signature. Built from what OS Studio already knows – nothing is sent anywhere.
@MainActor enum DeviceReport {
    static func save(device: FlashDevice, known: DeviceMonitor.Device?, photo: NSImage?, job: ReportJob) {
        let work = Array(HistoryLog.entries(forECID: device.ecid, in: ActivityLog.shared.entries).filter { $0.kind != .report }.prefix(job.isEmpty ? 12 : 8))
        let page = ReportPage(device: device, known: known, photo: photo, work: work, job: job, created: Date())
        let name = (known?.details?.serial ?? device.modelName).replacingOccurrences(of: "/", with: "-")
        guard export(page, fileName: String(localized: "Geräte-Bericht \(name) \(Date().formatted(.iso8601.year().month().day())).pdf")) else { return }
        ActivityLog.shared.record(.report, String(localized: "Geräte-Bericht · \(device.modelName)"),
                                  detail: (job.summary + ["ECID \(device.ecid)"]).joined(separator: " · "), success: true)
    }

    static func saveMac(_ health: MacHealth, job: ReportJob) {
        let page = MacReportPage(health: health, job: job, created: Date())
        let name = (health.serial ?? health.modelName ?? "Mac").replacingOccurrences(of: "/", with: "-")
        guard export(page, fileName: String(localized: "Mac-Bericht \(name) \(Date().formatted(.iso8601.year().month().day())).pdf")) else { return }
        ActivityLog.shared.record(.report, String(localized: "Mac-Bericht · \(health.modelName ?? "Mac")"),
                                  detail: (job.summary + [health.serial.map { String(localized: "Seriennummer \($0)") }].compactMap { $0 }).joined(separator: " · "), success: true)
    }

    static func saveRescue(_ rescue: Workshop.Rescue, job: ReportJob) {
        let name = [job.order.isEmpty ? rescue.title : job.order, rescue.disk].first { !$0.isEmpty } ?? "Festplatte"
        guard export(RescueReportPage(rescue: rescue, job: job, created: Date()), fileName: String(localized: "Datenrettung \(name.replacingOccurrences(of: "/", with: "-")) \(Date().formatted(.iso8601.year().month().day())).pdf")) else { return }
        ActivityLog.shared.record(.report, String(localized: "Bericht zur Datenrettung · \(rescue.disk)"), detail: job.summary.joined(separator: " · "), success: true)
    }

    static func saveCheck(_ check: Workshop.Check, job: ReportJob) {
        let title = RescueCheckList.reportTitle(check), name = [job.order, check.title, check.machine].first { !$0.isEmpty } ?? ""
        guard export(CheckReportPage(check: check, job: job, created: Date()), fileName: "\(title) \(name.replacingOccurrences(of: "/", with: "-")) \(Date().formatted(.iso8601.year().month().day())).pdf") else { return }
        ActivityLog.shared.record(.report, "\(title) · \(check.machine)", detail: job.summary.joined(separator: " · "), success: true)
    }

    /// "Software-Probleme": the macOS checkup result, kept at the order. Returns the written PDF so it can also be
    /// attached to the saved Werkstatt record; nil when cancelled or failed.
    static func saveSoftwareCheck(_ report: SoftwareReport, job: ReportJob) -> URL? {
        let name = [job.order.isEmpty ? report.title : report.title, job.order, report.machine].first { !$0.isEmpty } ?? "Mac"
        let page = SoftwareCheckReportPage(report: report, job: job, created: Date())
        guard let url = exportURL(page, fileName: String(localized: "Software-Bericht \(name.replacingOccurrences(of: "/", with: "-")) \(Date().formatted(.iso8601.year().month().day())).pdf"), paginated: true) else { return nil }
        ActivityLog.shared.record(.report, String(localized: "Software-Bericht · \(report.machine.isEmpty ? "Mac" : report.machine)"), detail: job.summary.joined(separator: " · "), success: true)
        return url
    }

    /// Builds a loan agreement PDF straight from a loaner's data (shop, borrower, device, dates), for the shop to
    /// print and have signed. Written to a temporary file and returned, so the caller can attach it to the record
    /// and open it for printing. No Save dialog – one click creates it. nil only when the render failed.
    static func loanerContract(_ loaner: Workshop.Loaner, shop: String) -> URL? {
        let page = LoanerContractPage(loaner: loaner, shop: shop, created: Date())
        // Plain German strings (no String(localized:)) – a German contract for the shop, not a localized UI string.
        let base = [loaner.borrowerName, loaner.device].first { !$0.isEmpty } ?? "Leihvertrag"
        let name = "Leihvertrag \(base.replacingOccurrences(of: "/", with: "-")).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try render(page, to: url); return url }
        catch {
            let alert = NSAlert(); alert.messageText = "Leihvertrag konnte nicht erstellt werden"
            alert.informativeText = error.localizedDescription; alert.runModal(); return nil
        }
    }

    /// Asks where to save, writes the PDF and opens it. false = cancelled or failed.
    @discardableResult
    private static func export<Page: View>(_ page: Page, fileName: String) -> Bool {
        exportURL(page, fileName: fileName) != nil
    }

    /// Like `export`, but returns the written file URL (for attaching it afterwards). Reports always render onto the
    /// shop's pre-printed letterhead (content in the white middle band), across as many A4 pages as the content needs.
    private static func exportURL<Page: View>(_ page: Page, fileName: String, paginated: Bool = false) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = fileName
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try renderLetterhead(page, to: url)
            NSWorkspace.shared.open(url)
            return url
        } catch {
            let alert = NSAlert(); alert.messageText = String(localized: "Bericht konnte nicht gespeichert werden")
            alert.informativeText = error.localizedDescription; alert.runModal()
            return nil
        }
    }

    static let size = CGSize(width: 595, height: 842)      // A4 in points

    /// Margins that keep every printed page clear of the shop's pre-printed compu-store letterhead – the logo/address
    /// header at the top and the dark contact band at the bottom. Applied on EVERY page, so multi-page reports fit too.
    static let letterheadTop: CGFloat = 190, letterheadBottom: CGFloat = 104, letterheadSide: CGFloat = 48

    private static func render<Page: View>(_ page: Page, to url: URL) throws {
        let renderer = ImageRenderer(content: page.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        var failed = true
        renderer.render { _, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil); draw(context); context.endPDFPage(); context.closePDF()
            failed = false
        }
        if failed { throw CocoaError(.fileWriteUnknown) }
    }

    /// Renders a content view (fixed A4 width, natural height) across as many A4 pages as it needs. The content is
    /// drawn once per page, clipped to the page and shifted up by one page each time – so nothing is cut off the way
    /// a single fixed page would clip a long report.
    private static func renderPaginated<Page: View>(_ page: Page, to url: URL) throws {
        let renderer = ImageRenderer(content: page.environment(\.colorScheme, .light))
        renderer.isOpaque = true
        var natural = size
        renderer.render { measured, _ in natural = measured }
        let pageCount = max(1, Int((natural.height / size.height).rounded(.up)))
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        renderer.render { _, draw in
            for i in 0..<pageCount {
                context.beginPDFPage(nil)
                context.saveGState()
                context.clip(to: CGRect(origin: .zero, size: size))
                // content top sits at y = natural.height (flipped); bring slice i to the top of the page
                context.translateBy(x: 0, y: size.height - natural.height + CGFloat(i) * size.height)
                draw(context)
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()
    }

    /// Renders a report onto the shop's pre-printed letterhead: content sits in the white middle band (side/top/bottom
    /// margins), the printed header and footer bands stay free – on EVERY page, so multi-page reports fit too. The page
    /// draws NO own logo or footer. Content flows across as many A4 pages as it needs.
    private static func renderLetterhead<Page: View>(_ page: Page, to url: URL) throws {
        let contentW = size.width - 2 * letterheadSide
        let usableH = size.height - letterheadTop - letterheadBottom
        let renderer = ImageRenderer(content: page.frame(width: contentW, alignment: .topLeading).environment(\.colorScheme, .light))
        renderer.isOpaque = true
        var natural = CGSize(width: contentW, height: usableH)
        renderer.render { measured, _ in natural = measured }
        let pageCount = max(1, Int((natural.height / usableH).rounded(.up)))
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        renderer.render { _, draw in
            for i in 0..<pageCount {
                context.beginPDFPage(nil)
                context.saveGState()
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(origin: .zero, size: size))
                // keep the printed header/footer bands free: draw only inside the white middle band
                context.clip(to: CGRect(x: letterheadSide, y: letterheadBottom, width: contentW, height: usableH))
                // content top sits at y = natural.height (flipped); bring slice i's top to the band's top (H - top)
                context.translateBy(x: letterheadSide, y: size.height - letterheadTop - natural.height + CGFloat(i) * usableH)
                draw(context)
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()
    }
}

/// Customer and order printed at the top of a report (all optional).
struct ReportJob: Equatable {
    var customer = ""
    var order = ""
    var problem = ""
    var isEmpty: Bool { [customer, order, problem].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    /// "Kunde: …", "Auftrag: …" for the history, so it can be searched later.
    var summary: [String] {
        var parts: [String] = []
        let customer = customer.trimmingCharacters(in: .whitespacesAndNewlines), order = order.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customer.isEmpty { parts.append(String(localized: "Kunde: \(customer)")) }
        if !order.isEmpty { parts.append(String(localized: "Auftrag: \(order)")) }
        return parts
    }
    /// Last entries per device for this app session, so a second report needs no retyping.
    @MainActor static var remembered: [String: ReportJob] = [:]
}

/// Asked before a report is saved: customer, order number and the reported problem.
struct ReportJobSheet: View {
    let title: String
    let subject: String
    @State var job: ReportJob
    let onCreate: (ReportJob) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconTile(symbol: "doc.richtext", color: .accentColor, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.title3.bold())
                    Text(verbatim: subject).foregroundStyle(.secondary)
                }
            }
            Text("Alle Felder sind freiwillig. Sie stehen oben im Bericht und im Verlauf – dort lässt sich später nach Kunde oder Auftrag suchen.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Kunde", text: $job.customer, prompt: Text("Name oder Firma"))
                TextField("Auftrag", text: $job.order, prompt: Text("z. B. 2026-0412"))
                TextField("Fehlerbeschreibung", text: $job.problem, prompt: Text("Was hat der Kunde gemeldet?"), axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped).scrollDisabled(true)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("PDF erstellen …") {
                    let filled = job
                    dismiss()
                    // Let the sheet close before the save panel opens.
                    DispatchQueue.main.async { onCreate(filled) }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 480)
    }
}

// MARK: Shared report parts

/// Report title block. No OS Studio logo or name: reports print onto the shop's pre-printed letterhead, which
/// already carries the compu-store logo and address at the top.
private struct ReportHeader: View {
    let title: String
    let created: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.system(size: 22, weight: .bold))
            Text(verbatim: created.formatted(date: .long, time: .shortened)).font(.system(size: 10)).foregroundStyle(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.gray.opacity(0.3)).frame(height: 1) }
    }
}

/// Customer, order and problem; nothing when all are empty.
private struct ReportJobBlock: View {
    let job: ReportJob
    var body: some View {
        if !job.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 30) {
                    if !job.customer.isEmpty { labeled(String(localized: "Kunde"), job.customer) }
                    if !job.order.isEmpty { labeled(String(localized: "Auftrag"), job.order) }
                }
                if !job.problem.isEmpty { labeled(String(localized: "Fehlerbeschreibung"), job.problem) }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
    private func labeled(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: label).font(.system(size: 9)).foregroundStyle(.gray)
            Text(verbatim: value).font(.system(size: 11, weight: .medium)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ReportNotes: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bemerkungen").font(.system(size: 13, weight: .semibold))
            VStack(spacing: 24) {
                ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Color.gray.opacity(0.45)).frame(height: 0.8) }
            }.padding(.top, 14)
            HStack(spacing: 30) {
                signature(String(localized: "Datum, Unterschrift Werkstatt"))
                signature(String(localized: "Datum, Unterschrift Kunde"))
            }.padding(.top, 14)
        }
    }
    private func signature(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Color.gray.opacity(0.6)).frame(height: 0.7)
            Text(verbatim: label).font(.system(size: 9)).foregroundStyle(.gray)
        }
    }
}

private struct ReportFooter: View {
    var body: some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        Text(verbatim: "OS Studio \(version) · Licensed by kislab").font(.system(size: 8)).foregroundStyle(.gray)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private func reportRow(_ label: String, _ value: String) -> some View {
    GridRow {
        Text(verbatim: label).foregroundStyle(.gray)
        Text(verbatim: value).fontWeight(.medium)
    }.font(.system(size: 11))
}

/// Coloured status line (Find My, battery, SSD).
private func statusBox(_ symbol: String, _ color: Color, _ title: String, _ detail: String? = nil) -> some View {
    HStack(spacing: 10) {
        Image(systemName: symbol).foregroundStyle(color)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).font(.system(size: 12, weight: .semibold))
            if let detail { Text(verbatim: detail).font(.system(size: 10)).foregroundStyle(.gray) }
        }
    }
    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
}

/// Hardware test, proof of erasure and the other reports of the rescue stick.
struct CheckReportPage: View {
    let check: Workshop.Check
    let job: ReportJob
    let created: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ReportHeader(title: RescueCheckList.reportTitle(check), created: created)
            ReportJobBlock(job: job)
            result
            if !check.results.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Geprüft").font(.system(size: 13, weight: .semibold))
                    ForEach(check.results, id: \.name) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: r.level == "good" ? "checkmark.circle.fill" : r.level == "bad" ? "xmark.octagon.fill" : r.level == "warning" ? "exclamationmark.triangle.fill" : "minus.circle").foregroundStyle(RescueCheckList.color(r.level)).frame(width: 14)
                            Text(verbatim: r.name).fontWeight(.semibold).frame(width: 130, alignment: .leading)
                            Text(verbatim: r.detail).fixedSize(horizontal: false, vertical: true)
                        }.font(.system(size: 10.5))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Angaben").font(.system(size: 13, weight: .semibold))
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 4) {
                    if !check.facts.contains(where: { $0.name == "Modell" }) {
                        if !check.machine.isEmpty { reportRow(String(localized: "Rechner"), check.machine) }
                        if !check.serial.isEmpty { reportRow(String(localized: "Seriennummer des Rechners"), check.serial) }
                    }
                    ForEach(check.facts, id: \.name) { reportRow($0.name, $0.value) }
                    if let date = check.updated { reportRow(String(localized: "Datum"), date.formatted(date: .long, time: .shortened)) }
                }
            }
            if check.kind == .erase { Text("Durchgeführt mit OSStudio Revive. Geprüft wurde durch Zurücklesen der Festplatte.").font(.system(size: 10)).foregroundStyle(.gray) }
            ReportNotes().padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.black)
    }
    @ViewBuilder private var result: some View {
        if check.kind == .erase, !check.provesErasure { statusBox("xmark.octagon.fill", .red, String(localized: "Nicht vollständig gelöscht"), check.message) }
        else if check.kind != .profile { statusBox(check.level == "good" ? "checkmark.seal.fill" : "exclamationmark.triangle.fill", RescueCheckList.color(check.level), check.message) }
    }
}

/// What the customer gets after a data rescue: state of the disk, what was saved, what is missing, and what to do now.
struct RescueReportPage: View {
    let rescue: Workshop.Rescue
    let job: ReportJob
    let created: Date
    private static func size(_ bytes: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ReportHeader(title: String(localized: "Bericht zur Datenrettung"), created: created)
            ReportJobBlock(job: job)
            VStack(alignment: .leading, spacing: 8) {
                Text("Festplatte").font(.system(size: 13, weight: .semibold))
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    reportRow(String(localized: "Modell"), rescue.disk.isEmpty ? "–" : rescue.disk)
                    if !rescue.serial.isEmpty { reportRow(String(localized: "Seriennummer"), rescue.serial) }
                    reportRow(String(localized: "Größe"), Self.size(rescue.diskBytes))
                    if let date = rescue.updated ?? rescue.created { reportRow(String(localized: "Gerettet am"), date.formatted(date: .long, time: .omitted)) }
                    reportRow(String(localized: "Umfang"), rescue.mode == "files" ? String(localized: "Einzelne Dateien und Ordner") : String(localized: "Ganze Festplatte"))
                }
                health
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Ergebnis").font(.system(size: 13, weight: .semibold))
                result
                HStack(spacing: 12) {
                    // 0 after the data was deleted from the target: say nothing instead of "0 bytes".
                    if rescue.rescuedBytes > 0 || rescue.state != "done" { number(String(localized: "Gerettet"), Self.size(rescue.rescuedBytes), .green) }
                    if let percent = rescue.savedPercent { number(String(localized: "Anteil"), percent.formatted(.number.precision(.fractionLength(0...2))) + " %", .green) }
                    number(String(localized: "Nicht lesbar"), rescue.badBytes > 0 ? Self.size(rescue.badBytes) : rescue.hasGaps ? String(localized: "Einzelne Dateien") : String(localized: "Nichts"), rescue.hasGaps ? .orange : .gray)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Unsere Empfehlung").font(.system(size: 13, weight: .semibold))
                ForEach(advice, id: \.self) { Text(verbatim: "•  " + $0).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            }
            ReportNotes().padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.black)
    }
    private var health: some View {
        switch rescue.health {
        case "good": statusBox("checkmark.seal.fill", .green, String(localized: "Zustand: in Ordnung"), rescue.healthDetail)
        case "warning": statusBox("exclamationmark.triangle.fill", .orange, String(localized: "Zustand: auffällig"), rescue.healthDetail)
        case "bad": statusBox("xmark.octagon.fill", .red, String(localized: "Zustand: defekt"), rescue.healthDetail)
        default: statusBox("questionmark.circle", .gray, String(localized: "Zustand: nicht auslesbar"), String(localized: "Die Festplatte gibt keine Auskunft über ihren Zustand."))
        }
    }
    private var result: some View {
        switch rescue.state {
        case "done" where !rescue.hasGaps: statusBox("checkmark.circle.fill", .green, String(localized: "Vollständig gerettet"), rescue.mode == "files" ? String(localized: "Alle ausgewählten Dateien konnten gelesen werden.") : String(localized: "Jeder Bereich der Festplatte konnte gelesen werden."))
        case "done": statusBox("exclamationmark.circle.fill", .orange, String(localized: "Gerettet, mit Lücken"), String(localized: "Einige Stellen waren nicht mehr lesbar. Einzelne Dateien können deshalb beschädigt sein oder fehlen."))
        case "failed": statusBox("xmark.circle.fill", .red, String(localized: "Rettung nicht gelungen"), String(localized: "Die Daten ließen sich mit unseren Mitteln nicht oder nicht vollständig lesen."))
        default: statusBox("pause.circle.fill", .orange, String(localized: "Rettung nicht abgeschlossen"), String(localized: "Gerettet ist nur der bisher gelesene Teil."))
        }
    }
    private var advice: [String] {
        var list: [String] = []
        if rescue.health == "bad" || rescue.health == "warning" || rescue.badBytes > 0 { list.append(String(localized: "Die alte Festplatte nicht weiter verwenden, sie kann jederzeit ganz ausfallen.")) }
        if rescue.state == "failed" { list.append(String(localized: "Bei sehr wichtigen Daten hilft ein Datenrettungslabor. Die Festplatte bis dahin nicht mehr einschalten.")) }
        if rescue.state != "failed" { list.append(String(localized: "Bitte die geretteten Daten bald prüfen, besonders die wichtigsten Dateien.")) }
        list.append(String(localized: "Künftig regelmäßig sichern, am besten an zwei verschiedenen Orten."))
        return list
    }
    private func number(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.system(size: 9)).foregroundStyle(.gray)
            Text(verbatim: value).font(.system(size: 17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ReportPage: View {
    let device: FlashDevice
    let known: DeviceMonitor.Device?
    let photo: NSImage?
    let work: [HistoryEntry]
    let job: ReportJob
    let created: Date

    private var details: DeviceMonitor.Details? { known?.details }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ReportHeader(title: String(localized: "Geräte-Bericht"), created: created)
            ReportJobBlock(job: job)
            deviceBlock
            findMyBlock
            workBlock
            ReportNotes().padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.black)
    }

    private var deviceBlock: some View {
        HStack(alignment: .top, spacing: 20) {
            Group {
                if let photo { Image(nsImage: photo).resizable().interpolation(.high).scaledToFit() }
                else { Image(systemName: device.productType.hasPrefix("iPad") ? "ipad" : "iphone").font(.system(size: 50, weight: .light)).foregroundStyle(.gray) }
            }.frame(width: 80, height: 110)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: device.modelName).font(.system(size: 17, weight: .semibold))
                if let name = known?.name, !name.isEmpty, name != "iPhone/iPad", name != device.modelName {
                    Text(verbatim: name).font(.system(size: 11)).foregroundStyle(.gray)
                }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    reportRow(String(localized: "Modell-ID"), device.productType.isEmpty ? "–" : device.productType)
                    reportRow("ECID", device.ecid)
                    reportRow(String(localized: "Seriennummer"), details?.serial ?? "–")
                    if let known, !known.version.isEmpty {
                        reportRow(known.productType.hasPrefix("iPad") ? "iPadOS" : "iOS", [known.version, details?.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
                    }
                    if let battery = details?.battery { reportRow(String(localized: "Akku"), "\(battery) %") }
                    if let total = details?.totalBytes, total > 0 {
                        reportRow(String(localized: "Speicher"), String(localized: "\(ByteCountFormatter.string(fromByteCount: details?.freeBytes ?? 0, countStyle: .file)) frei von \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"))
                    }
                    if let activation = details?.activation {
                        reportRow(String(localized: "Aktivierung"), activation == "Activated" ? String(localized: "Aktiviert") : activation == "Unactivated" ? String(localized: "Nicht aktiviert") : activation)
                    }
                }
                if let read = details?.read {
                    Text("Werte gelesen: \(read.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 9)).foregroundStyle(.gray)
                } else {
                    Text("Akku, Speicher und Seriennummer sind nur bekannt, wenn das Gerät vorher entsperrt im Normalmodus verbunden war.")
                        .font(.system(size: 9)).foregroundStyle(.gray).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var findMyBlock: some View {
        if DeviceDiscovery.isMac(device.productType) { return AnyView(macLockBlock) }
        return AnyView(phoneFindMyBlock)
    }

    /// A Mac in DFU or recovery mode doesn't report Activation Lock over the cable.
    private var macLockBlock: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: FindMyCheck.macTitle).font(.system(size: 12, weight: .semibold))
                Text(verbatim: FindMyCheck.macShort).font(.system(size: 10)).foregroundStyle(.gray)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var phoneFindMyBlock: some View {
        let state = details?.findMy
        let color: Color = state == true ? .orange : state == false ? .green : .gray
        let title: String = state == true ? String(localized: "„Wo ist?“ ist an – Aktivierungssperre aktiv")
            : state == false ? String(localized: "„Wo ist?“ ist aus – keine Aktivierungssperre")
            : String(localized: "„Wo ist?“ – Status nicht bekannt")
        return HStack(spacing: 10) {
            Image(systemName: state == true ? "lock.fill" : state == false ? "checkmark.seal.fill" : "questionmark.circle").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 12, weight: .semibold))
                if state == true {
                    Text("Nach dem Löschen fragt das Gerät nach der Apple-ID des Besitzers.").font(.system(size: 10)).foregroundStyle(.gray)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var workBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Durchgeführte Arbeiten").font(.system(size: 13, weight: .semibold))
            if work.isEmpty {
                Text("Mit OS Studio wurden an diesem Gerät noch keine Arbeiten erfasst.").font(.system(size: 11)).foregroundStyle(.gray)
            } else {
                VStack(spacing: 0) {
                    ForEach(work) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(verbatim: entry.date.formatted(date: .numeric, time: .shortened)).frame(width: 100, alignment: .leading).foregroundStyle(.gray)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: entry.title).fontWeight(.medium)
                                let detail = entry.detail.replacingOccurrences(of: "ECID \(device.ecid) · ", with: "")
                                if !detail.isEmpty, detail != "ECID \(device.ecid)" { Text(verbatim: detail).foregroundStyle(.gray).lineLimit(2) }
                            }
                            Spacer(minLength: 6)
                            Text(entry.success ? String(localized: "Erfolgreich") : String(localized: "Fehlgeschlagen"))
                                .fontWeight(.semibold).foregroundStyle(entry.success ? Color.green : Color.red)
                        }
                        .font(.system(size: 10)).padding(.vertical, 5)
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.gray.opacity(0.15)).frame(height: 0.5) }
                    }
                }
            }
        }
    }

}

/// The customer handout for a "Software-Probleme" check: verdict, profile, every hint/problem in full, and the
/// checks that were fine named compactly – so it fits one A4 page and prints cleanly.
struct SoftwareCheckReportPage: View {
    let report: SoftwareReport
    let job: ReportJob
    let created: Date

    private static func color(_ level: String) -> Color {
        switch level { case "good": return .green; case "warn": return .orange; case "bad": return .red; default: return .gray }
    }
    private static func symbol(_ level: String) -> String {
        switch level { case "good": return "checkmark.circle.fill"; case "warn": return "exclamationmark.triangle.fill"; case "bad": return "xmark.octagon.fill"; default: return "info.circle.fill" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ReportHeader(title: String(localized: "Software-Bericht"), created: created)
            ReportJobBlock(job: job)
            verdict
            if !report.facts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Angaben").font(.system(size: 13, weight: .semibold))
                    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 4) {
                        ForEach(report.facts.indices, id: \.self) { i in
                            if report.facts[i].count >= 2 { reportRow(report.facts[i][0], report.facts[i][1]) }
                        }
                        reportRow(String(localized: "Geprüft am"), report.started.isEmpty ? created.formatted(date: .long, time: .shortened) : report.started)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Ergebnis der Prüfung").font(.system(size: 13, weight: .semibold))
                ForEach(report.groups, id: \.self) { group in groupBlock(group) }
            }
            ReportNotes().padding(.top, 10)
        }
        // Height grows with the content; the report is written across as many A4 pages as needed, all on the letterhead.
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.black)
    }

    @ViewBuilder private var verdict: some View {
        let title = report.level == "good" ? String(localized: "Keine Probleme gefunden")
            : report.level == "bad" ? String(localized: "Es wurden Probleme gefunden")
            : String(localized: "Ein paar Hinweise")
        let n = report.items.filter { $0.level == "warn" || $0.level == "bad" }.count
        statusBox(Self.symbol(report.level == "good" ? "good" : report.level == "bad" ? "bad" : "warn"),
                  Self.color(report.level), title,
                  n > 0 ? String(localized: "\(n) Punkt(e) brauchen Aufmerksamkeit – siehe unten.") : String(localized: "Alle geprüften Punkte sind in Ordnung."))
    }

    @ViewBuilder private func groupBlock(_ group: String) -> some View {
        let items = report.items.filter { $0.group == group }
        let flagged = items.filter { $0.level != "good" }
        let good = items.filter { $0.level == "good" }
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: group).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.gray)
            ForEach(flagged) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.symbol(item.level)).foregroundStyle(Self.color(item.level)).font(.system(size: 9)).frame(width: 12)
                    Text(verbatim: item.name).fontWeight(.semibold).frame(width: 150, alignment: .leading)
                    Text(verbatim: item.text).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 10))
            }
            if !good.isEmpty {
                Text(verbatim: String(localized: "In Ordnung: ") + good.map(\.name).joined(separator: ", "))
                    .font(.system(size: 9)).foregroundStyle(.gray).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A4 loan agreement ("Leihvertrag") built from a loaner record, for the shop to print and have signed.
/// German only (a contract for the German shop), so every piece of text is verbatim and not localized.
struct LoanerContractPage: View {
    let loaner: Workshop.Loaner
    let shop: String
    let created: Date

    private func date(_ d: Date?) -> String { d.map { $0.formatted(date: .long, time: .omitted) } ?? "–" }

    // The contract is meant to be printed onto the pre-printed compu store letterhead. So it draws NO own logo
    // and NO footer, and leaves the top (printed logo + address header) and the bottom (dark contact band) free.
    // Adjust these if the content ever collides with the letterhead.
    private let topInset: CGFloat = 190   // clear the printed header (logo + address block)
    private let bottomInset: CGFloat = 104 // clear the dark footer band
    private let sideInset: CGFloat = 48

    /// Full postal address of the lending store, by location (= workshop.userName / the signed-in location).
    /// Hardcoded on the shop's request; the letterhead itself only shows the Regensburg head office.
    /// Returns the lines shown under "Verleiher". Unknown location → just the store name, so nothing is invented.
    static func storeAddress(for location: String) -> [String] {
        let name = location.trimmingCharacters(in: .whitespacesAndNewlines)
        // Standortname (wie in OS Studio angemeldet) → komplette Store-Adresse + Telefon.
        let map: [String: [String]] = [
            "Erlangen": ["compustore PC GmbH", "Hauptstraße 28", "91054 Erlangen", "Tel. 09131 5309966"],
            "Nürnberg": ["compustore PC GmbH", "Theresienstraße 9", "90403 Nürnberg", "Tel. 0911 2350660"],
        ]
        if let addr = map[name] { return addr }
        return name.isEmpty ? ["compu store:"] : ["compu store: \(name)"]
    }

    private let terms = [
        "Das Leihgerät bleibt Eigentum des Verleihers und wird nur vorübergehend überlassen.",
        "Der Entleiher behandelt das Gerät sorgfältig und gibt es spätestens zum vereinbarten Rückgabedatum vollständig und im überlassenen Zustand zurück.",
        "Für Verlust, Diebstahl oder Beschädigung des Geräts während der Leihzeit haftet der Entleiher.",
        "Das Gerät wird nicht an Dritte weitergegeben.",
        "Der Entleiher sichert seine Daten selbst; für Datenverlust wird nicht gehaftet.",
        "Die angegebenen Daten des Entleihers werden nur zur Abwicklung dieser Leihe verwendet.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Leihvertrag").font(.system(size: 20, weight: .bold))
                Text(verbatim: "Erstellt am \(created.formatted(date: .long, time: .omitted))")
                    .font(.system(size: 9)).foregroundStyle(.gray)
            }

            HStack(alignment: .top, spacing: 24) {
                party("Verleiher", Self.storeAddress(for: shop))
                party("Entleiher", [loaner.borrowerName, loaner.borrowerPhone].filter { !$0.isEmpty })
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Leihgerät").font(.system(size: 13, weight: .semibold))
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 4) {
                    row("Gerät", loaner.device.isEmpty ? "–" : loaner.device)
                    row("Seriennummer", loaner.serial.isEmpty ? "–" : loaner.serial)
                    if !loaner.serviceNumber.isEmpty { row("Service-Nummer", loaner.serviceNumber) }
                    row("Ausgeliehen am", date(loaner.lentAt))
                    row("Rückgabe bis", date(loaner.dueAt))
                    if !loaner.note.isEmpty { row("Bemerkung", loaner.note) }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "Bedingungen").font(.system(size: 13, weight: .semibold))
                ForEach(terms.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(i + 1).").foregroundStyle(.gray).frame(width: 16, alignment: .trailing)
                        Text(verbatim: terms[i]).fixedSize(horizontal: false, vertical: true)
                    }.font(.system(size: 10.5))
                }
            }

            Spacer(minLength: 20)

            HStack(alignment: .bottom, spacing: 36) {
                signature("Ort, Datum")
                signature("Unterschrift Entleiher")
                signature("Unterschrift Verleiher")
            }
        }
        .padding(EdgeInsets(top: topInset, leading: sideInset, bottom: bottomInset, trailing: sideInset))
        .frame(width: DeviceReport.size.width, height: DeviceReport.size.height, alignment: .topLeading)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: label).foregroundStyle(.gray)
            Text(verbatim: value).fontWeight(.medium)
        }.font(.system(size: 11))
    }
    private func party(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.gray)
            if lines.isEmpty { Text(verbatim: "–").font(.system(size: 13)) }
            else { ForEach(lines, id: \.self) { Text(verbatim: $0).font(.system(size: 13, weight: .medium)) } }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func signature(_ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Color.gray.opacity(0.5)).frame(height: 1)
            Text(verbatim: caption).font(.system(size: 9)).foregroundStyle(.gray)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A4 report about this Mac: model, serial, macOS, battery and SSD state, customer/order and signatures.
private struct MacReportPage: View {
    let health: MacHealth
    let job: ReportJob
    let created: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ReportHeader(title: String(localized: "Mac-Bericht"), created: created)
            ReportJobBlock(job: job)
            HStack(alignment: .top, spacing: 20) {
                Image(systemName: health.hasBattery ? "laptopcomputer" : "desktopcomputer").font(.system(size: 50, weight: .light))
                    .foregroundStyle(.gray).frame(width: 80, height: 80)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: health.modelName ?? "Mac").font(.system(size: 17, weight: .semibold))
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                        reportRow(String(localized: "Modell-ID"), health.modelIdentifier ?? "–")
                        reportRow(String(localized: "Seriennummer"), health.serial ?? "–")
                        if let chip = health.chip { reportRow(String(localized: "Chip"), chip) }
                        if let memory = health.memory { reportRow(String(localized: "Arbeitsspeicher"), memory) }
                        reportRow("macOS", "\(HostSystem.version) (\(HostSystem.build))")
                        if let disk = MacHealthStore.startVolume() {
                            reportRow(String(localized: "Startvolume"), String(localized: "\(ByteCountFormatter.string(fromByteCount: disk.free, countStyle: .file)) frei von \(ByteCountFormatter.string(fromByteCount: disk.total, countStyle: .file))"))
                        }
                    }
                }
            }
            if health.hasBattery {
                let ok = health.batteryOK
                statusBox(ok == false ? "exclamationmark.triangle.fill" : "battery.75percent", ok == false ? .orange : .green,
                          MacHealthView.batteryTitle(health), MacHealthView.batteryDetail(health))
            }
            ForEach(health.drives.indices, id: \.self) { index in
                let drive = health.drives[index]
                let ok = drive.smart.map { $0.lowercased() == "verified" }
                statusBox(ok == false ? "exclamationmark.triangle.fill" : "internaldrive", ok == false ? .red : ok == true ? .green : .gray,
                          MacHealthView.driveTitle(drive), drive.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) })
            }
            ReportNotes().padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.black)
    }
}
