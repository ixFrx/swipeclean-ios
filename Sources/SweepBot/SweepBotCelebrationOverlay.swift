import SwiftUI

/// Translucent dark-glass overlay displaying SweepBot actively sweeping/vacuuming during Trash deletion.
@MainActor
struct SweepBotActiveOverlay: View {
    let title: String
    let subtitle: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.84)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                SweepBotView(mood: .sweeping, size: 190)

                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .padding(24)
        }
    }
}

/// Celebratory full-screen OLED victory overlay featuring SweepBot v2, 120fps confetti burst,
/// rolling numeric odometer counter, and 3-step celebratory haptic sequence.
@MainActor
struct SweepBotCelebrationOverlay: View {
    let bytesReclaimed: Int64
    let itemCount: Int
    let shrunkOriginalsCleared: Int
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var displayedBytes: Int64 = 0
    @State private var appeared = false

    private var headlineLabel: String {
        if displayedBytes > 0 {
            return "+\(ByteSizeFormatter.formatHero(displayedBytes)) Reclaimed!"
        }
        let noun = itemCount == 1 ? "Item" : "Items"
        return "\(itemCount.formatted()) \(noun) Cleaned!"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.90)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 18) {
                SweepBotView(mood: .celebrating, size: 220)
                    .scaleEffect(appeared ? 1.0 : 0.72)
                    .opacity(appeared ? 1.0 : 0.0)

                VStack(spacing: 8) {
                    Text(headlineLabel)
                        .font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText())
                        .multilineTextAlignment(.center)

                    let noun = itemCount == 1 ? "item" : "items"
                    Text("\(itemCount.formatted()) \(noun) moved to iOS Recently Deleted")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))

                    if shrunkOriginalsCleared > 0 {
                        let origNoun = shrunkOriginalsCleared == 1 ? "shrunk original" : "shrunk originals"
                        Text("Includes \(shrunkOriginalsCleared) \(origNoun) (net savings already counted once in Verified Storage Freed).")
                            .font(.caption)
                            .foregroundStyle(OLEDTheme.cyanAccent.opacity(0.88))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    Text("Empty Recently Deleted in Apple Photos to free storage on disk immediately.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.54))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.top, 2)
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    onDismiss()
                } label: {
                    Text("Awesome")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: 240)
                        .padding(.vertical, 15)
                        .background(
                            LinearGradient(
                                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(26)
        }
        .onAppear {
            HapticsManager.shared.celebrationSequence()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) {
                appeared = true
            }
            animateRollingCounter()
        }
    }

    private func animateRollingCounter() {
        guard bytesReclaimed > 0 else {
            displayedBytes = 0
            return
        }
        if reduceMotion {
            displayedBytes = bytesReclaimed
            return
        }
        Task { @MainActor in
            let steps = 14
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                let eased = 1.0 - pow(1.0 - fraction, 3.0)
                withAnimation(.easeOut(duration: 0.055)) {
                    displayedBytes = Int64((Double(bytesReclaimed) * eased).rounded())
                }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            withAnimation(.easeOut(duration: 0.08)) {
                displayedBytes = bytesReclaimed
            }
        }
    }
}
