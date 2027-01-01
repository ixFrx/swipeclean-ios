import Foundation
import Observation

/// Smart Thermal Cooldown & Proactive Pacing Guard observing `ProcessInfo.thermalStateDidChangeNotification`.
///
/// - **Proactive Pacing (`.fair`)**: Extends inter-item breathers (+3s in Steady mode) BEFORE overheating occurs.
/// - **Cooldown Guard (`.serious` / `.critical`)**: Pauses cleanly between items, polling every 5s until temperature
///   drops back to `.nominal`/`.fair` (with zero repeated notification spam), then automatically resumes!
@MainActor
@Observable
final class ThermalGuard {
    private(set) var currentThermalState: ProcessInfo.ThermalState
    private(set) var isCoolingDown: Bool = false
    private(set) var cooldownSecondsRemaining: Int = 0
    private(set) var cooldownElapsedSeconds: Int = 0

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
                guard let self else { return }
                let previous = self.currentThermalState
                self.currentThermalState = nextState
                if previous != nextState {
                    Task.detached(priority: .utility) {
                        await BatchDiagnosticsLogger.shared.log(
                            category: "Thermal",
                            "Device thermal state changed: \(Self.label(for: previous)) → \(Self.label(for: nextState))"
                        )
                    }
                }
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isWarm: Bool {
        currentThermalState == .fair
    }

    var isHot: Bool {
        currentThermalState == .serious || currentThermalState == .critical
    }

    var isCritical: Bool {
        currentThermalState == .critical
    }

    var statusLabel: String {
        Self.label(for: currentThermalState)
    }

    /// Plain-language live telemetry pill label combining pace mode and thermal state.
    func telemetryPillTitle(paceMode: CompressionPaceMode) -> String {
        if isCoolingDown {
            return L10n.pick("Cooling down…", ar: "جارٍ التبريد…")
        }
        switch currentThermalState {
        case .nominal:
            return L10n.pick("\(paceMode.title) Pace • Cool", ar: "\(paceMode.title) • بارد")
        case .fair:
            return paceMode == .steady
                ? L10n.pick("Steady Pace • Warm (pacing)", ar: "هادئ وآمن • دافئ (تخفيف تلقائي)")
                : L10n.pick("Fast Pace • Warm", ar: "سريع • دافئ")
        case .serious:
            return L10n.pick("Hot • Cooling soon", ar: "ساخن • سيبرد قريباً")
        case .critical:
            return L10n.pick("Very Hot • Cooldown active", ar: "ساخن جداً • التبريد نشط")
        @unknown default:
            return L10n.pick("\(paceMode.title) Pace", ar: paceMode.title)
        }
    }

    /// Calculates the adaptive micro-breather (in seconds) between files based on pace mode,
    /// item size, media kind, and proactive thermal state.
    func recommendedAdaptiveBreatherSeconds(
        paceMode: CompressionPaceMode,
        fileSizeBytes: Int64,
        isVideo: Bool
    ) -> TimeInterval {
        currentThermalState = ProcessInfo.processInfo.thermalState

        switch paceMode {
        case .steady:
            let base: TimeInterval
            if isVideo {
                if fileSizeBytes >= 500_000_000 {
                    base = 4.0      // Monster video (>500 MB)
                } else if fileSizeBytes >= 150_000_000 {
                    base = 2.5      // Heavy video (150–500 MB)
                } else {
                    base = 1.5      // Standard video (<150 MB)
                }
            } else {
                base = 0.25         // Photo / Screenshot
            }

            // Proactive thermal pacing: extend breather by +3s when device warms to .fair
            if currentThermalState == .fair {
                return base + 3.0
            }
            return base

        case .fast:
            let base: TimeInterval = isVideo ? 0.15 : 0.05
            if currentThermalState == .fair {
                return base + 1.0
            }
            return base
        }
    }

    /// Pauses cleanly between batch items if thermal state requires cooldown:
    /// - In `Steady` pace (or when `guardEnabled` is true): triggers on `.serious` and `.critical`.
    /// - In `Fast` pace with guard off: still strictly protects the device on `.critical`!
    /// Checks every 5 seconds until state returns to `.nominal`/`.fair` (zero notification spam).
    func waitForSafeTemperatureIfNeeded(
        paceMode: CompressionPaceMode,
        guardEnabled: Bool,
        onCooldownTick: (@MainActor () -> Void)? = nil
    ) async {
        currentThermalState = ProcessInfo.processInfo.thermalState
        let shouldPause: Bool = {
            if currentThermalState == .critical { return true }
            if (paceMode == .steady || guardEnabled) && currentThermalState == .serious { return true }
            return false
        }()

        guard shouldPause else {
            isCoolingDown = false
            cooldownSecondsRemaining = 0
            cooldownElapsedSeconds = 0
            return
        }

        isCoolingDown = true
        cooldownElapsedSeconds = 0
        // Allow up to 180s for .serious, or wait until .critical drops cleanly
        let maxSeriousWaitSeconds = 180
        var elapsed = 0

        await BatchDiagnosticsLogger.shared.log(
            category: "Thermal",
            "Pausing batch cleanly for thermal cooldown (\(statusLabel))."
        )

        while !Task.isCancelled {
            currentThermalState = ProcessInfo.processInfo.thermalState
            if !isHot {
                break
            }
            if !isCritical && elapsed >= maxSeriousWaitSeconds {
                break
            }

            cooldownElapsedSeconds = elapsed
            cooldownSecondsRemaining = isCritical ? max(5, 30) : max(5, maxSeriousWaitSeconds - elapsed)
            onCooldownTick?()

            // Poll in 1-second slices (checking thermal state every 5 seconds) so cancellation is instant
            for _ in 0..<5 {
                if Task.isCancelled { break }
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    break
                }
                elapsed += 1
                cooldownElapsedSeconds = elapsed
                if !isCritical {
                    cooldownSecondsRemaining = max(0, maxSeriousWaitSeconds - elapsed)
                }
            }
        }

        isCoolingDown = false
        cooldownSecondsRemaining = 0
        cooldownElapsedSeconds = 0

        if !Task.isCancelled {
            await BatchDiagnosticsLogger.shared.log(
                category: "Thermal",
                "Thermal cooldown finished after \(elapsed)s — resuming batch."
            )
        }
    }

    private nonisolated static func label(for state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Cool"
        case .fair: return "Warm"
        case .serious: return "Hot (Cooling)"
        case .critical: return "Very Hot (Cooling)"
        @unknown default: return "Normal"
        }
    }
}
