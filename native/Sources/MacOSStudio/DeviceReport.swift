import AppKit
import SwiftUI
import StudioCore
import UniformTypeIdentifiers

/// One-page A4 PDF about an iPhone/iPad for the customer: device facts, Find My, work done (from the history),
/// plus space for notes and a signature. Built from what OS Studio already knows – nothing is sent anywhere.
@MainActor enum DeviceReport {
    static func save(device: FlashDevice, known: DeviceMonitor.Device?, photo: NSImage?) {
        let work = Array(HistoryLog.entries(forECID: device.ecid, in: ActivityLog.shared.entries).prefix(12))
        let page = ReportPage(device: device, known: known, photo: photo, work: work, created: Date())
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let name = (known?.details?.serial ?? device.modelName).replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = String(localized: "Geräte-Bericht \(name) \(Date().formatted(.iso8601.year().month().day())).pdf")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try render(page, to: url)
            NSWorkspace.shared.open(url)
        } catch {
            let alert = NSAlert(); alert.messageText = String(localized: "Bericht konnte nicht gespeichert werden")
            alert.informativeText = error.localizedDescription; alert.runModal()
        }
    }

    static let size = CGSize(width: 595, height: 842)      // A4 in points

    private static func render(_ page: ReportPage, to url: URL) throws {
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
}

private struct ReportPage: View {
    let device: FlashDevice
    let known: DeviceMonitor.Device?
    let photo: NSImage?
    let work: [HistoryEntry]
    let created: Date

    private var details: DeviceMonitor.Details? { known?.details }
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            deviceBlock
            findMyBlock
            workBlock
            Spacer(minLength: 0)
            notesBlock
            footer
        }
        .padding(40)
        .frame(width: DeviceReport.size.width, height: DeviceReport.size.height, alignment: .topLeading)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Geräte-Bericht").font(.system(size: 24, weight: .bold))
                Text(verbatim: created.formatted(date: .long, time: .shortened)).font(.system(size: 11)).foregroundStyle(.gray)
            }
            Spacer()
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text(verbatim: "OS Studio").font(.system(size: 13, weight: .semibold))
            }
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.gray.opacity(0.3)).frame(height: 1) }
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
                    row(String(localized: "Modell-ID"), device.productType.isEmpty ? "–" : device.productType)
                    row("ECID", device.ecid)
                    row(String(localized: "Seriennummer"), details?.serial ?? "–")
                    if let known, !known.version.isEmpty {
                        row(known.productType.hasPrefix("iPad") ? "iPadOS" : "iOS", [known.version, details?.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
                    }
                    if let battery = details?.battery { row(String(localized: "Akku"), "\(battery) %") }
                    if let total = details?.totalBytes, total > 0 {
                        row(String(localized: "Speicher"), String(localized: "\(ByteCountFormatter.string(fromByteCount: details?.freeBytes ?? 0, countStyle: .file)) frei von \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"))
                    }
                    if let activation = details?.activation {
                        row(String(localized: "Aktivierung"), activation == "Activated" ? String(localized: "Aktiviert") : activation == "Unactivated" ? String(localized: "Nicht aktiviert") : activation)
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

    private var notesBlock: some View {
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

    private var footer: some View {
        Text(verbatim: "OS Studio \(version) · Licensed by kislab").font(.system(size: 8)).foregroundStyle(.gray)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: label).foregroundStyle(.gray)
            Text(verbatim: value).fontWeight(.medium)
        }.font(.system(size: 11))
    }
}
