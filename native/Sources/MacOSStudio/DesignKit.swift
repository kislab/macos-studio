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
