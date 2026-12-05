import SwiftUI
import StudioCore

/// Drawn iPhone/iPad outline for the guided DFU card: the buttons to hold light up for the current step,
/// and a countdown ring runs around the device.
struct DFUIllustration: View {
    enum Key { case volumeUp, volumeDown, side, home }
    let method: DFUGuide.Method
    let step: Int?
    let progress: Double
    let remaining: Int

    private var isPad: Bool { method == .faceIDiPad || method == .homeButtoniPad }
    private var hasHome: Bool { method == .homeButtoniPhone || method == .homeButtoniPad }
    /// Buttons held in each step (the quick presses of the first Face-ID step are not shown).
    private var held: Set<Key> {
        guard let step else { return [] }
        let table: [Set<Key>] = switch method {
        case .faceIDiPhone, .faceIDiPad: [[.side], [.side, .volumeDown], [.volumeDown]]
        case .iPhone7: [[.side, .volumeDown], [.volumeDown]]
        case .homeButtoniPhone, .homeButtoniPad: [[.home, .side], [.home]]
        }
        return step < table.count ? table[step] : []
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.14), lineWidth: 8)
            Circle().trim(from: 0, to: step == nil ? 0 : progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
            device.frame(width: isPad ? 96 : 70, height: isPad ? 128 : 136)
            if step != nil {
                Text(verbatim: "\(remaining)")
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 210, height: 210)
    }

    private var device: some View {
        let body = RoundedRectangle(cornerRadius: isPad ? 12 : 16)
        return ZStack {
            body.fill(Color.primary.opacity(0.85))
            body.inset(by: 4).fill(Color(nsColor: .windowBackgroundColor).opacity(step == nil ? 0.9 : 0.15))
            if hasHome {
                Circle().stroke(color(.home), lineWidth: held.contains(.home) ? 3 : 1.5).frame(width: 14, height: 14)
                    .background(Circle().fill(held.contains(.home) ? Color.accentColor.opacity(0.35) : .clear))
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 5)
            }
        }
        // Buttons: iPhone – volume on the left, side button on the right; iPad – top button on the top edge, volume on the right.
        .overlay(alignment: isPad ? .topTrailing : .topLeading) {
            if isPad {
                key(.side, horizontal: true).offset(x: -16, y: -4)
            } else {
                VStack(spacing: 6) { key(.volumeUp); key(.volumeDown) }.offset(x: -3, y: 34)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isPad { VStack(spacing: 5) { key(.volumeUp); key(.volumeDown) }.offset(x: 3, y: 22) }
            else { key(.side).offset(x: 3, y: 40) }
        }
    }

    private func key(_ key: Key, horizontal: Bool = false) -> some View {
        let on = held.contains(key)
        return Capsule().fill(color(key))
            .frame(width: horizontal ? 22 : (on ? 5 : 3), height: horizontal ? (on ? 5 : 3) : 20)
            .shadow(color: on ? Color.accentColor : .clear, radius: 5)
    }
    private func color(_ key: Key) -> Color { held.contains(key) ? .accentColor : .secondary }
}
