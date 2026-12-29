import Foundation
import Observation

/// Smart Thermal Cooldown Guard observing `ProcessInfo.thermalStateDidChangeNotification`.
/// If the iPhone hits `.serious` or `.critical` mid-wave (with guard enabled), pauses cleanly
/// between items until thermal state returns to `.nominal`/`.fair` (checking every 5s, max 90s),
/// displaying SweepBot's cooling state and automatically resuming!
@MainActor
@Observable
final class ThermalGuard {
    private(set) var currentThermalState: ProcessInfo.ThermalState
    private(set) var isCoolingDown: Bool = false
    private(set) var cooldownSecondsRemaining: Int = 0

    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        self.currentThermalState = ProcessInfo.processInfo.thermalState
        self.observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let nextState = ProcessInfo.processInfo.thermalState
            Task { @MainActor [weak self] in
                self?.currentThermalState = nextState
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isHot: Bool {
        currentThermalState == .serious || currentThermalState == .critical
    }

    var statusLabel: String {
        switch currentThermalState {
        case .nominal: return "Cool"
        case .fair: return "Warm"
        case .serious: return "Hot (Cooling)"
        case .critical: return "Very Hot (Cooling)"
        @unknown default: return "Normal"
        }
    }

    /// Pauses cleanly between wave items if thermal state is `.serious` or `.critical`,
    /// polling every 5 seconds up to 90 seconds or until temperature returns to `.nominal`/`.fair`.
    func waitForSafeTemperatureIfNeeded(guardEnabled: Bool) async {
        currentThermalState = ProcessInfo.processInfo.thermalState
        guard guardEnabled, isHot else {
            isCoolingDown = false
            cooldownSecondsRemaining = 0
            return
        }

        isCoolingDown = true
        let maxCooldownSeconds = 90
        var elapsed = 0

        while elapsed < maxCooldownSeconds {
            if Task.isCancelled { break }
            currentThermalState = ProcessInfo.processInfo.thermalState
            if !isHot { break }

            cooldownSecondsRemaining = max(0, maxCooldownSeconds - elapsed)
            let stepSeconds = min(5, maxCooldownSeconds - elapsed)
            for tick in 0..<stepSeconds {
                if Task.isCancelled { break }
                cooldownSecondsRemaining = max(0, maxCooldownSeconds - (elapsed + tick))
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    break
                }
            }
            elapsed += stepSeconds
        }

        isCoolingDown = false
        cooldownSecondsRemaining = 0
    }
}
