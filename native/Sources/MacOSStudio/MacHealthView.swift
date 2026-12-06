import AppKit
import SwiftUI
import StudioCore

/// Reads this Mac's state with `system_profiler` (read-only, no password) once per visit.
@MainActor final class MacHealthStore: ObservableObject {
    static let shared = MacHealthStore()
    @Published private(set) var health: MacHealth?
    @Published private(set) var loading = false
    @Published private(set) var read: Date?

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        async let hardware = Self.profile("SPHardwareDataType")
        async let power = Self.profile("SPPowerDataType")
        async let nvme = Self.profile("SPNVMeDataType")
        async let sata = Self.profile("SPSerialATADataType")
        let (h, p, n, s) = await (hardware, power, nvme, sata)
        health = MacHealth.parse(hardware: h, power: p, storage: [n, s].compactMap { $0 })
        read = Date()
    }

    private static func profile(_ type: String) async -> Data? {
        // stderr is dropped: warnings there would break the JSON.
        guard let result = try? await Command().run("/bin/sh", ["-c", "/usr/sbin/system_profiler \(type) -json 2>/dev/null"], timeout: 60),
              result.status == 0 else { return nil }
        return Data(result.output.utf8)
    }

    static func startVolume() -> (total: Int64, free: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return (Int64(total), free)
    }
}

/// "Mac-Zustand": battery health and cycles, SSD SMART status, storage and hardware of this Mac, plus a PDF report.
struct MacHealthView: View {
    @ObservedObject var store = MacHealthStore.shared
    @State private var askJob = false
    @State private var askLabel = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    PageHeader(title: String(localized: "Mac-Zustand"), subtitle: String(localized: "Akku, SSD und Ausstattung dieses Macs – praktisch vor dem Neuaufsetzen oder Verkaufen."))
                    Spacer()
                    if store.loading { ProgressView().controlSize(.small).padding(.top, 8) }
                    Button { Task { await store.load() } } label: { Image(systemName: "arrow.clockwise") }
                        .help("Werte neu lesen").disabled(store.loading)
                    Button { askLabel = true } label: { Label("Etikett …", systemImage: "qrcode") }
                        .disabled(store.health == nil)
                    Button { askJob = true } label: { Label("Bericht (PDF) …", systemImage: "doc.richtext") }
                        .buttonStyle(.borderedProminent).disabled(store.health == nil)
                }
                if let health = store.health {
                    hero(health)
                    if health.activationLock == true { lockBanner }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], alignment: .leading, spacing: 14) {
                        if let lock = health.activationLock {
                            tile(lock ? "lock.fill" : "lock.open", lock ? .orange : .green, String(localized: "Aktivierungssperre"),
                                 Self.lockTitle(lock), detail: Self.lockDetail(lock))
                        }
                        if health.hasBattery { batteryTile(health); cyclesTile(health) }
                        ForEach(health.drives.indices, id: \.self) { driveTile(health.drives[$0]) }
                    }
                    StorageBar(installerBytes: 0, showsInstallers: false)
                    Label("Alle Werte stammen aus dem Systembericht von macOS. Es wird nichts verändert und nichts gesendet.", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Systembericht wird gelesen …").foregroundStyle(.secondary)
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
                }
            }
            .padding(.bottom, 8)
        }
        .task { if store.health == nil { await store.load() } }
        .sheet(isPresented: $askLabel) {
            let job = ReportJob.remembered["mac"] ?? ReportJob()
            LabelSheet(subject: store.health?.modelName ?? "Mac",
                       info: LabelInfo(job: job, model: [store.health?.modelName, store.health?.modelIdentifier].compactMap { $0 }.joined(separator: " · "),
                                       serial: store.health?.serial)) { info in
                ReportJob.remembered["mac"] = info.updating(job)
                info.record()
            }
        }
        .sheet(isPresented: $askJob) {
            ReportJobSheet(title: String(localized: "Mac-Bericht erstellen"), subject: store.health?.modelName ?? "Mac",
                           job: ReportJob.remembered["mac"] ?? ReportJob()) { job in
                ReportJob.remembered["mac"] = job
                if let health = store.health { DeviceReport.saveMac(health, job: job) }
            }
        }
    }

    private func hero(_ health: MacHealth) -> some View {
        HStack(spacing: 20) {
            Image(systemName: health.hasBattery ? "laptopcomputer" : "desktopcomputer")
                .font(.system(size: 48, weight: .light)).foregroundStyle(Color.accentColor)
                .frame(width: 96, height: 96).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: health.modelName ?? "Mac").font(.title2.bold())
                Text(verbatim: [health.modelIdentifier, health.chip, health.memory].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                Text(verbatim: "macOS \(HostSystem.version) (\(HostSystem.build))").foregroundStyle(.secondary)
                if let serial = health.serial {
                    HStack(spacing: 6) {
                        Text("Seriennummer").foregroundStyle(.secondary)
                        Text(verbatim: serial).fontWeight(.semibold).textSelection(.enabled)
                    }.font(.callout)
                }
            }
            Spacer()
            if let read = store.read {
                Text("Stand \(read.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    /// Like "Wo ist?" on an iPhone: a locked Mac can't be set up by a buyer.
    private var lockBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Aktivierungssperre ist an").font(.headline)
                Text("Vor dem Verkauf oder Neuaufsetzen „Wo ist?“ ausschalten und den Mac vom Apple Account abmelden. Sonst kann ihn niemand ohne dein Passwort einrichten.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Apple Account öffnen") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings")!)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.35)))
    }

    private func batteryTile(_ health: MacHealth) -> some View {
        let ok = health.batteryOK
        return tile(ok == false ? "exclamationmark.triangle.fill" : "battery.75percent", ok == false ? .orange : .green,
                    String(localized: "Akku-Zustand"),
                    health.maxCapacity.map { String(localized: "\($0) % der ursprünglichen Kapazität") } ?? Self.ratingText(health.batteryHealth),
                    detail: Self.ratingText(health.batteryHealth) + (health.charge.map { " · " + String(localized: "geladen \($0) %") } ?? "")
                        + (health.charging == true ? " · " + String(localized: "lädt") : ""),
                    progress: health.maxCapacity.map { Double($0) / 100 })
    }
    private func cyclesTile(_ health: MacHealth) -> some View {
        let cycles = health.cycleCount
        return tile("arrow.triangle.2.circlepath", (cycles ?? 0) >= 1000 ? .orange : .blue, String(localized: "Ladezyklen"),
                    cycles.map { String($0) } ?? "–",
                    detail: String(localized: "Apple nennt 1000 Zyklen als Richtwert für MacBooks"),
                    progress: cycles.map { min(1, Double($0) / 1000) })
    }
    private func driveTile(_ drive: MacHealth.Drive) -> some View {
        let ok = drive.smart.map { $0.lowercased() == "verified" }
        return tile(ok == false ? "exclamationmark.triangle.fill" : "internaldrive", ok == false ? .red : ok == true ? .green : .secondary,
                    String(localized: "Interne SSD"), Self.driveTitle(drive),
                    detail: [drive.name, drive.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }].compactMap { $0 }.joined(separator: " · "))
    }

    private func tile(_ symbol: String, _ color: Color, _ caption: String, _ value: String, detail: String, progress: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, color: color, size: 34)
                Text(caption).foregroundStyle(.secondary)
            }
            Text(verbatim: value).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
            if let progress { ProgressView(value: min(max(progress, 0), 1)).tint(color) }
            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading).card()
    }

    // Texts shared with the PDF report.

    static func ratingText(_ rating: String?) -> String {
        switch rating?.lowercased() {
        case "good", "normal": String(localized: "Apple-Bewertung: Gut")
        case nil: String(localized: "Keine Bewertung")
        case "service recommended"?: String(localized: "Apple-Bewertung: Service empfohlen")
        default: String(localized: "Apple-Bewertung: \(rating ?? "")")
        }
    }
    static func batteryTitle(_ health: MacHealth) -> String {
        let capacity = health.maxCapacity.map { String(localized: "Akku: \($0) % der ursprünglichen Kapazität") } ?? String(localized: "Akku")
        return capacity + (health.cycleCount.map { " · " + String(localized: "\($0) Ladezyklen") } ?? "")
    }
    static func lockTitle(_ on: Bool) -> String {
        on ? String(localized: "Aktivierungssperre an") : String(localized: "Aktivierungssperre aus")
    }
    static func lockDetail(_ on: Bool) -> String {
        on ? String(localized: "Vor Verkauf oder Neuaufsetzen „Wo ist?“ ausschalten") : String(localized: "Bereit für Verkauf oder Neuaufsetzen")
    }
    static func batteryDetail(_ health: MacHealth) -> String { ratingText(health.batteryHealth) }
    static func driveTitle(_ drive: MacHealth.Drive) -> String {
        switch drive.smart?.lowercased() {
        case "verified": String(localized: "SSD in Ordnung (SMART: bestätigt)")
        case nil: String(localized: "SSD meldet keinen SMART-Status")
        default: String(localized: "SSD meldet Probleme (SMART: \(drive.smart ?? ""))")
        }
    }
}
