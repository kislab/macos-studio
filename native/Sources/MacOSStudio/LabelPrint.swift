import AppKit
import CoreImage.CIFilterBuiltins
import PDFKit
import SwiftUI
import StudioCore

/// Common label rolls; sizes in millimetres (width × height, landscape).
enum LabelSize: String, CaseIterable, Identifiable {
    case brother62x29, dymo89x36, dymo57x32, dymo101x54
    var id: String { rawValue }
    var millimetres: CGSize {
        switch self {
        case .brother62x29: CGSize(width: 62, height: 29)
        case .dymo89x36: CGSize(width: 89, height: 36)
        case .dymo57x32: CGSize(width: 57, height: 32)
        case .dymo101x54: CGSize(width: 101, height: 54)
        }
    }
    var points: CGSize { CGSize(width: millimetres.width * 72 / 25.4, height: millimetres.height * 72 / 25.4) }
    var title: String {
        switch self {
        case .brother62x29: "62 × 29 mm (Brother DK-11209)"
        case .dymo89x36: "89 × 36 mm (Dymo 99012)"
        case .dymo57x32: "57 × 32 mm (Dymo 11354)"
        case .dymo101x54: "101 × 54 mm (Dymo 99014)"
        }
    }
}

/// What the QR code on the label contains.
enum LabelCode: String, CaseIterable, Identifiable {
    case order, serial, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .order: String(localized: "Auftrag")
        case .serial: String(localized: "Seriennummer")
        case .all: String(localized: "Alle Angaben")
        }
    }
}

struct LabelInfo: Equatable {
    var customer = ""
    var order = ""
    var model = ""
    var serial = ""
    /// Extra line, e.g. the ECID of an iPhone without a readable serial number.
    var extra = ""

    func code(_ kind: LabelCode) -> String {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        switch kind {
        case .order: return trim(order).isEmpty ? code(.serial) : trim(order)
        case .serial: return [serial, extra].map(trim).first { !$0.isEmpty } ?? trim(model)
        case .all:
            return [(String(localized: "Kunde"), customer), (String(localized: "Auftrag"), order), (String(localized: "Modell"), model),
                    (String(localized: "Seriennummer"), serial), ("", extra)]
                .filter { !trim($0.1).isEmpty }
                .map { $0.0.isEmpty ? trim($0.1) : "\($0.0): \(trim($0.1))" }
                .joined(separator: "\n")
        }
    }
}

enum LabelPrinter {
    /// Sharp black-and-white QR code; nil for empty text.
    static func qrCode(_ text: String) -> NSImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: output.extent.size)
    }

    /// Renders the label as a one-page PDF at its real size and opens the macOS print panel
    /// (which also offers "Als PDF sichern"). Returns true when it was printed.
    @MainActor static func print(_ info: LabelInfo, size: LabelSize, code: LabelCode) -> Bool {
        let points = size.points
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OS-Studio-Etikett-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = ImageRenderer(content: LabelView(info: info, size: size, code: code).environment(\.colorScheme, .light))
        var written = false
        renderer.render { _, draw in
            var box = CGRect(origin: .zero, size: points)
            guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil); draw(context); context.endPDFPage(); context.closePDF()
            written = true
        }
        guard written, let document = PDFDocument(url: url) else { return false }
        let printInfo = NSPrintInfo()
        printInfo.paperSize = points
        printInfo.topMargin = 0; printInfo.bottomMargin = 0; printInfo.leftMargin = 0; printInfo.rightMargin = 0
        printInfo.orientation = .landscape
        printInfo.jobDisposition = .spool
        guard let operation = document.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else { return false }
        operation.jobTitle = String(localized: "Etikett \(info.order.isEmpty ? info.model : info.order)")
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        return operation.run()
    }
}

/// The printed label: QR code on the left, customer, order, model and serial on the right.
struct LabelView: View {
    let info: LabelInfo
    let size: LabelSize
    let code: LabelCode

    var body: some View {
        let points = size.points
        let pad = points.height * 0.08
        let qrSide = points.height - 2 * pad
        let base = points.height / 9
        HStack(alignment: .center, spacing: pad) {
            if let qr = LabelPrinter.qrCode(info.code(code)) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: qrSide, height: qrSide)
            }
            VStack(alignment: .leading, spacing: base * 0.15) {
                if !info.order.isEmpty { line(info.order, size: base * 1.35, weight: .heavy) }
                if !info.customer.isEmpty { line(info.customer, size: base * 1.05, weight: .semibold) }
                if !info.model.isEmpty { line(info.model, size: base * 0.9, weight: .regular) }
                if !info.serial.isEmpty { line("SN " + info.serial, size: base * 0.85, weight: .medium, mono: true) }
                if !info.extra.isEmpty { line(info.extra, size: base * 0.7, weight: .regular, mono: true) }
            }
            Spacer(minLength: 0)
        }
        .padding(pad)
        .frame(width: points.width, height: points.height, alignment: .leading)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }

    private func line(_ text: String, size: CGFloat, weight: Font.Weight, mono: Bool = false) -> some View {
        Text(verbatim: text)
            .font(.system(size: size, weight: weight, design: mono ? .monospaced : .default))
            .lineLimit(1).minimumScaleFactor(0.5)
    }
}

/// Sheet to fill in and print a label for a device or its box.
struct LabelSheet: View {
    let subject: String
    @State var info: LabelInfo
    /// Called after printing with the customer/order typed here, so the report can reuse them.
    let onPrinted: (LabelInfo) -> Void
    @AppStorage("labelSize") private var sizeRaw = LabelSize.dymo89x36.rawValue
    @AppStorage("labelCode") private var codeRaw = LabelCode.order.rawValue
    @Environment(\.dismiss) private var dismiss

    private var size: LabelSize { LabelSize(rawValue: sizeRaw) ?? .dymo89x36 }
    private var code: LabelCode { LabelCode(rawValue: codeRaw) ?? .order }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconTile(symbol: "qrcode", color: .accentColor, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Etikett drucken").font(.title3.bold())
                    Text(verbatim: subject).foregroundStyle(.secondary)
                }
            }
            Form {
                TextField("Kunde", text: $info.customer, prompt: Text("Name oder Firma"))
                TextField("Auftrag", text: $info.order, prompt: Text("z. B. 2026-0412"))
                TextField("Modell", text: $info.model)
                TextField("Seriennummer", text: $info.serial)
                Picker("Etikettengröße", selection: $sizeRaw) {
                    ForEach(LabelSize.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                }
                Picker("QR-Code enthält", selection: $codeRaw) {
                    ForEach(LabelCode.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                }
            }
            .formStyle(.grouped).scrollDisabled(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Vorschau").font(.caption).foregroundStyle(.secondary)
                LabelView(info: info, size: size, code: code)
                    .scaleEffect(previewScale, anchor: .topLeading)
                    .frame(width: size.points.width * previewScale, height: size.points.height * previewScale, alignment: .topLeading)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
                    .frame(maxWidth: .infinity)
                Text("Mit dem Handy oder einem Barcode-Scanner lesen – der Inhalt lässt sich direkt im Verlauf suchen.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Drucken …") {
                    let filled = info, size = size, code = code
                    dismiss()
                    DispatchQueue.main.async {
                        if LabelPrinter.print(filled, size: size, code: code) { onPrinted(filled) }
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 520)
    }

    private var previewScale: CGFloat { min(2, 400 / size.points.width) }
}

extension LabelInfo {
    init(job: ReportJob, model: String, serial: String?, extra: String = "") {
        self.init(customer: job.customer, order: job.order, model: model, serial: serial ?? "", extra: extra)
    }
    /// Keeps customer and order in sync with the report sheet of the same device.
    func updating(_ job: ReportJob) -> ReportJob {
        var job = job
        job.customer = customer; job.order = order
        return job
    }

    @MainActor func record() {
        let job = ReportJob(customer: customer, order: order, problem: "")
        ActivityLog.shared.record(.report, String(localized: "Etikett · \(model.isEmpty ? "Gerät" : model)"),
                                  detail: (job.summary + [serial.isEmpty ? nil : String(localized: "Seriennummer \(serial)"), extra.isEmpty ? nil : extra]
                                    .compactMap { $0 }).joined(separator: " · "), success: true)
    }
}
