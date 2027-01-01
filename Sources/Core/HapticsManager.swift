import UIKit

/// Centralized haptic feedback controller tuned for crisp 120Hz ProMotion interactions.
@MainActor
final class HapticsManager {
    static let shared = HapticsManager()

    private let thresholdGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let notificationGenerator = UINotificationFeedbackGenerator()

    private init() {}

    func selectionTick() {
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    func prepareForSwipe() {
        thresholdGenerator.prepare()
    }

    func swipeThresholdCrossed() {
        thresholdGenerator.impactOccurred(intensity: 0.9)
        thresholdGenerator.prepare()
    }

    func swipeThresholdReleased() {
        softGenerator.impactOccurred(intensity: 0.5)
    }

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

    func buttonTap() {
        lightGenerator.impactOccurred(intensity: 0.8)
        lightGenerator.prepare()
    }

    func undo() {
        softGenerator.impactOccurred(intensity: 0.75)
    }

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

    func deletionFailed() {
        notificationGenerator.notificationOccurred(.error)
    }
}
