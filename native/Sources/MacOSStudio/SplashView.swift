import AppKit
import SwiftUI

/// Start screen while the Apple catalog and the update check load: app icon in a spinning light ring,
/// slowly drifting background glow and three steps that tick off one after another.
struct SplashView: View {
    @ObservedObject var startup: StartupState
    @ObservedObject var updates: AppUpdates
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var steps: [(String, String)] {
        [(String(localized: "Updates"), "arrow.triangle.2.circlepath"),
         (String(localized: "Katalog"), "square.stack.3d.up"),
         (String(localized: "Bereit"), "checkmark")]
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                background(t)
                VStack(spacing: 0) {
                    emblem(t)
                        .scaleEffect(appeared ? 1 : 0.82)
                        .opacity(appeared ? 1 : 0)
                    VStack(spacing: 6) {
                        Text("OS Studio").font(.system(size: 34, weight: .bold))
                        Text("Installer, USB & Firmware").font(.title3).foregroundStyle(.secondary)
                    }
                    .padding(.top, 30)
                    .offset(y: appeared ? 0 : 12).opacity(appeared ? 1 : 0)
                    stepRow.padding(.top, 34).opacity(appeared ? 1 : 0)
                    if let update = updates.launchUpdate {
                        updatePanel(update, t).padding(.top, 22)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        shimmerBar(t).padding(.top, 22)
                        Text(startup.phase).font(.callout).foregroundStyle(.secondary).padding(.top, 12)
                            .contentTransition(.opacity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.75)) { appeared = true } }
        .animation(.easeInOut(duration: 0.35), value: startup.step)
        .animation(.easeInOut(duration: 0.25), value: startup.phase)
        .animation(.easeInOut(duration: 0.3), value: updates.launchUpdate)
    }

    /// "Update gefunden – Version X wird geladen, einen Moment …" with a real progress bar.
    private func updatePanel(_ update: LaunchUpdate, _ t: Double) -> some View {
        let title: String = switch update.stage {
        case .found, .downloading: String(localized: "Update gefunden – Version \(update.version) wird geladen, einen Moment …")
        case .extracting: String(localized: "Update wird vorbereitet, einen Moment …")
        case .installing: String(localized: "Update wird installiert – OS Studio startet gleich neu …")
        }
        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: update.stage == .installing ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(title).font(.callout.weight(.semibold))
            }
            if let progress = update.progress, update.stage != .installing {
                VStack(spacing: 5) {
                    ProgressView(value: progress).progressViewStyle(.linear).frame(width: 300)
                    Text(verbatim: "\(Int((progress * 100).rounded())) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else {
                shimmerBar(t)
            }
            if update.stage != .installing {
                Button("Ohne Update starten") { updates.skipLaunchUpdate() }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Two soft colour blobs drifting slowly behind the content.
    private func background(_ t: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                Circle().fill(Color.blue.opacity(0.22)).frame(width: w * 0.6).blur(radius: 120)
                    .offset(x: -w * 0.18 + sin(t * 0.35) * 60, y: -h * 0.18 + cos(t * 0.3) * 40)
                Circle().fill(Color.purple.opacity(0.16)).frame(width: w * 0.5).blur(radius: 120)
                    .offset(x: w * 0.22 + cos(t * 0.28) * 70, y: h * 0.2 + sin(t * 0.33) * 50)
            }
        }
        .ignoresSafeArea()
    }

    /// App icon with a rotating gradient arc and a softly pulsing halo.
    private func emblem(_ t: Double) -> some View {
        let pulse = (sin(t * 2.2) + 1) / 2
        return ZStack {
            Circle().fill(Color.blue.opacity(0.10 + 0.08 * pulse)).frame(width: 190, height: 190)
                .scaleEffect(0.94 + 0.06 * pulse)
            Circle().stroke(Color.primary.opacity(0.06), lineWidth: 4).frame(width: 164, height: 164)
            Circle()
                .trim(from: 0, to: 0.32)
                .stroke(AngularGradient(colors: [.blue.opacity(0), .cyan, .blue, .purple], center: .center),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .frame(width: 164, height: 164)
                .rotationEffect(.degrees(t * 220))
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().scaledToFit().frame(width: 112, height: 112)
                .shadow(color: .blue.opacity(0.25), radius: 18, y: 8)
                .offset(y: -3 * pulse)
        }
    }

    /// Updates → Katalog → Bereit, each turning green when done.
    private var stepRow: some View {
        HStack(spacing: 10) {
            ForEach(steps.indices, id: \.self) { index in
                let done = startup.step > index, active = startup.step == index
                HStack(spacing: 6) {
                    Image(systemName: done ? "checkmark.circle.fill" : steps[index].1)
                        .font(.system(size: 12, weight: .semibold))
                    Text(steps[index].0).font(.caption.weight(.semibold))
                }
                .foregroundStyle(done ? Color.green : active ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background((done ? Color.green : active ? Color.accentColor : Color.secondary).opacity(active || done ? 0.14 : 0.08), in: Capsule())
                if index < steps.count - 1 {
                    Capsule().fill(done ? Color.green.opacity(0.5) : Color.secondary.opacity(0.2)).frame(width: 18, height: 2)
                }
            }
        }
    }

    /// Thin bar with a light sweeping across it.
    private func shimmerBar(_ t: Double) -> some View {
        let width: CGFloat = 240
        let x = CGFloat((t * 0.8).truncatingRemainder(dividingBy: 1.4) - 0.2) * width
        return Capsule().fill(Color.secondary.opacity(0.15)).frame(width: width, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [.blue.opacity(0), .blue, .cyan, .blue.opacity(0)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 90, height: 4).offset(x: x - 45)
            }
            .clipShape(Capsule())
    }
}
