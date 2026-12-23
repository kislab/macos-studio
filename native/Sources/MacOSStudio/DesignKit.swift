import SwiftUI

/// Shared look of the 1.9 design: page headers, cards with a thin outline and card titles with a tinted icon square.
/// Used by every page so they match the "Übersicht".

/// Large page title with a short subtitle.
struct PageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 28, weight: .bold))
            Text(subtitle).foregroundStyle(.secondary)
        }
    }
}

/// Section title inside a card: tinted icon square plus bold title.
struct CardTitle: View {
    let title: Text
    let symbol: String
    var color: Color = .accentColor
    /// Pass localized text (`String(localized:)`); the string check only sees those.
    init(_ title: String, symbol: String, color: Color = .accentColor) {
        self.title = Text(verbatim: title); self.symbol = symbol; self.color = color
    }
    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, color: color)
            title.font(.headline)
        }
    }
}

/// Numbered step title (1, 2, …) for guided pages such as "USB erstellen".
struct StepTitle: View {
    let number: Int
    let title: String
    var done = false
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor)
                if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)) }
                else { Text(verbatim: "\(number)").font(.system(size: 13, weight: .bold)) }
            }
            .foregroundStyle(.white).frame(width: 26, height: 26)
            Text(title).font(.headline)
        }
    }
}

/// Small rounded square with an SF Symbol, as on the home page tiles.
struct IconTile: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.47, weight: .semibold)).foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.27))
    }
}

extension View {
    /// Card surface: plain background (or a light tint) with a thin outline.
    func card(radius: CGFloat = 14, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return self
            .background(tint.map { AnyShapeStyle($0.opacity(0.08)) } ?? AnyShapeStyle(.background), in: shape)
            .overlay(shape.stroke(tint.map { $0.opacity(0.22) } ?? Color(nsColor: .separatorColor).opacity(0.5)))
    }
}

/// Small license note in the bottom-right corner of the window (always English).
struct LicenseMark: View {
    var body: some View {
        Text(verbatim: "Licensed by kislab")
            .font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
            .padding(.trailing, 12).padding(.bottom, 7)
            .allowsHitTesting(false)
            .accessibilityLabel(Text(verbatim: "Licensed by kislab"))
    }
}

/// Row of pill buttons for a quick filter ("Alle", "iPhone", …); the selected one is filled.
struct FilterChips: View {
    let options: [String]
    @Binding var selection: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(options.indices, id: \.self) { index in
                let on = selection == index
                Button { selection = index } label: {
                    Text(options[index]).font(.callout.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.background), in: Capsule())
                        .overlay(Capsule().stroke(on ? Color.clear : Color(nsColor: .separatorColor).opacity(0.6)))
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }
    }
}

/// Large search field used at the top of list pages.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.title3)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .card(radius: 10)
    }
}

/// Disk usage of the start volume with the share taken by macOS installers.
struct StorageBar: View {
    let installerBytes: Int64
    /// Off on pages that are not about installers (e.g. "Mac-Zustand").
    var showsInstallers = true
    private var volume: (total: Double, free: Double)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage, total > 0 else { return nil }
        return (Double(total), Double(free))
    }
    var body: some View {
        if let volume {
            let installers = min(Double(installerBytes), volume.total)
            let used = max(0, volume.total - volume.free - installers)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Speicher").font(.headline)
                    Spacer()
                    Text(showsInstallers ? String(localized: "\(String(format: "%.1f", installers / 1e9)) GB Installer · \(String(format: "%.0f", volume.free / 1e9)) GB frei von \(String(format: "%.0f", volume.total / 1e9)) GB")
                                         : String(localized: "\(String(format: "%.0f", volume.free / 1e9)) GB frei von \(String(format: "%.0f", volume.total / 1e9)) GB"))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.indigo).frame(width: geo.size.width * used / volume.total)
                        Rectangle().fill(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(installers > 0 ? 3 : 0, geo.size.width * installers / volume.total))
                        Spacer(minLength: 0)
                    }
                    .background(Color.secondary.opacity(0.18)).clipShape(Capsule())
                }.frame(height: 10)
                HStack(spacing: 14) {
                    legend(.indigo, String(localized: "System & Daten"))
                    if showsInstallers { legend(.orange, String(localized: "Installer")) }
                    legend(.secondary.opacity(0.4), String(localized: "Frei"))
                }.font(.caption).foregroundStyle(.secondary)
            }
            .padding(16).card()
        }
    }
    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) { Circle().fill(color).frame(width: 8, height: 8); Text(text) }
    }
}

/// Progress bar of the app: a thick rounded track with a coloured gradient fill. Without a value a
/// segment runs from left to right until the amount is known.
struct StudioBar: View {
    /// 0…1, or nil while the amount is unknown.
    let value: Double?
    var color: Color = .accentColor
    var height: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                if let value {
                    let part = min(max(value, 0), 1)
                    if part > 0 {
                        fill.frame(width: max(height, geo.size.width * part))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: part)
                    }
                } else if reduceMotion {
                    fill.opacity(0.35)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        let width = geo.size.width * 0.3
                        fill.frame(width: width).offset(x: -width + (geo.size.width + width) * phase)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(Text("Fortschritt"))
        .accessibilityValue(Text(verbatim: value.map { "\(Int(($0 * 100).rounded())) %" } ?? ""))
    }
    private var fill: some View {
        Capsule().fill(color)
            .overlay(Capsule().fill(LinearGradient(colors: [.black.opacity(0.12), .white.opacity(0.28)], startPoint: .leading, endPoint: .trailing)))
    }
}

/// Large percentage next to the title of a running job.
struct PercentText: View {
    /// 0…100
    let value: Double?
    var color: Color = .accentColor
    var body: some View {
        if let value {
            // Rounded down: “100 %” only when it is really finished.
            Text(verbatim: "\(Int(min(max(value, 0), 100) + 0.0001)) %")
                .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(color)
        }
    }
}
