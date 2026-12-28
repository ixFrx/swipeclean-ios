import UIKit

/// Centralized haptic feedback controller tuned for crisp 120Hz swipe interactions.
@MainActor
final class HapticsManager {
    static let shared = HapticsManager()

    private let thresholdGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let notificationGenerator = UINotificationFeedbackGenerator()

    private init() {}

    /// Warms the Taptic Engine right as a drag begins for zero-latency feedback.
    func prepareForSwipe() {
        thresholdGenerator.prepare()
    }

    /// Fires when the user crosses the horizontal swipe decision threshold.
    func swipeThresholdCrossed() {
        thresholdGenerator.impactOccurred(intensity: 0.9)
        thresholdGenerator.prepare()
    }

    /// Fires a subtle cue when dragging back below the threshold.
    func swipeThresholdReleased() {
        softGenerator.impactOccurred(intensity: 0.5)
    }

    /// Crisp tactile confirmation when a swipe commits to Trash or Keep.
    func swipeCommitted(_ decision: SwipeDecision) {
        switch decision {
        case .trash:
            thresholdGenerator.impactOccurred(intensity: 0.78)
            thresholdGenerator.prepare()
        case .keep:
            softGenerator.impactOccurred(intensity: 0.72)
            softGenerator.prepare()
        }
    }

    /// Fires on quick-action button taps (Trash / Keep / Sort).
    func buttonTap() {
        lightGenerator.impactOccurred(intensity: 0.8)
        lightGenerator.prepare()
    }

    /// Fires when Undo restores the previous card.
    func undo() {
        softGenerator.impactOccurred(intensity: 0.75)
    }

    /// Fires when a batch deletion succeeds.
    func deletionSucceeded() {
        notificationGenerator.notificationOccurred(.success)
    }

    /// 3-tap celebratory haptic rhythm (.medium → .rigid → .success) for SweepBot Victory overlays.
    func celebrationSequence() {
        thresholdGenerator.prepare()
        rigidGenerator.prepare()
        notificationGenerator.prepare()

        thresholdGenerator.impactOccurred(intensity: 0.88)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000)
            self?.rigidGenerator.impactOccurred(intensity: 0.95)
            try? await Task.sleep(nanoseconds: 110_000_000)
            self?.notificationGenerator.notificationOccurred(.success)
        }
    }

    /// Fires if a batch deletion encounters an error.
    func deletionFailed() {
        notificationGenerator.notificationOccurred(.error)
    }
}
