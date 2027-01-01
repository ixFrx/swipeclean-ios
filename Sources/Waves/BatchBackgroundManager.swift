import AVFoundation
import Foundation
import Observation
import UIKit

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

private struct SendableBGTaskBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Manages dual-layer background execution strictly while a Wave / Batch Shrink job is running,
/// and tears everything down completely on finish, pause, cancel, or expiration.
///
/// - **Layer 1:** Silent `.mixWithOthers` in-memory WAV `AVAudioPlayer` keep-alive + `beginBackgroundTask`
/// - **Layer 2:** Hardened iOS 26 `BGContinuedProcessingTask` (guarded with `#available(iOS 26.0, *)`,
///   exact case-sensitive `Bundle.main.bundleIdentifier`, static duplicate-registration protection,
///   explicit `request.strategy = .queue`, continuous progress heartbeat, graceful `expirationHandler`
///   wired back to `ChunkedBatchEngine`, and silent sideloading fallback).
@MainActor
@Observable
final class BatchBackgroundManager {
    static let shared = BatchBackgroundManager()

    private static let keepRunningDefaultsKey = "swipeclean_batchKeepRunningInBackground"
    private static let autoOLEDBlackoutDefaultsKey = "swipeclean_autoOLEDBlackoutEnabled"
    /// Tracks every identifier ever registered with `BGTaskScheduler` during this app lifetime so we
    /// NEVER call `BGTaskScheduler.shared.register` twice for the same ID (which throws fatal ObjC exception).
    private static var registeredTaskIdentifiers = Set<String>()

    var keepRunningInBackground: Bool {
        didSet {
            UserDefaults.standard.set(keepRunningInBackground, forKey: Self.keepRunningDefaultsKey)
        }
    }

    /// Automatically fades active foreground batches into `#000000` OLED Blackout Mode after 30s of
    /// inactivity (ON by default) so overnight runs stay awake in foreground without screen burn-in or Auto-Lock.
    var autoOLEDBlackoutEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoOLEDBlackoutEnabled, forKey: Self.autoOLEDBlackoutDefaultsKey)
        }
    }

    @ObservationIgnored private var isSessionActive = false
    @ObservationIgnored private var activeSessionToken: UUID = UUID()
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var silentAudioPlayer: AVAudioPlayer?
    @ObservationIgnored private var audioInterruptionObserver: NSObjectProtocol?

    @ObservationIgnored private var continuedTaskHolder: AnyObject?
    @ObservationIgnored private var continuedTaskFinished = false
    @ObservationIgnored private var onSystemExpiration: (@MainActor () -> Void)?

    @ObservationIgnored private var lastKnownCompletedCount: Int = 0
    @ObservationIgnored private var lastKnownTotalCount: Int = 1
    @ObservationIgnored private var lastKnownItemProgress: Double = 0
    @ObservationIgnored private var lastKnownSavedBytes: Int64 = 0
    @ObservationIgnored private var lastKnownPaceMode: CompressionPaceMode = .steady
    @ObservationIgnored private var lastKnownCoolingDown: Bool = false
    @ObservationIgnored private var lastKnownETAText: String?
    @ObservationIgnored private var lastKnownMediaLabel: String = "Media"
    @ObservationIgnored private var lastLiveActivityUpdateTime: Date = .distantPast

    init() {
        if UserDefaults.standard.object(forKey: Self.keepRunningDefaultsKey) != nil {
            self.keepRunningInBackground = UserDefaults.standard.bool(forKey: Self.keepRunningDefaultsKey)
        } else {
            self.keepRunningInBackground = true
        }
        if UserDefaults.standard.object(forKey: Self.autoOLEDBlackoutDefaultsKey) != nil {
            self.autoOLEDBlackoutEnabled = UserDefaults.standard.bool(forKey: Self.autoOLEDBlackoutDefaultsKey)
        } else {
            self.autoOLEDBlackoutEnabled = true
        }
    }

    func startBatchSession(
        totalCount: Int,
        completedCount: Int,
        savedBytes: Int64,
        paceMode: CompressionPaceMode,
        mediaLabel: String,
        onExpiration: @escaping @MainActor () -> Void
    ) {
        stopBatchSession(succeeded: false)
        isSessionActive = true
        let sessionToken = UUID()
        activeSessionToken = sessionToken
        onSystemExpiration = onExpiration
        lastKnownTotalCount = max(1, totalCount)
        lastKnownCompletedCount = max(0, completedCount)
        lastKnownItemProgress = 0
        lastKnownSavedBytes = max(0, savedBytes)
        lastKnownPaceMode = paceMode
        lastKnownCoolingDown = false
        lastKnownETAText = nil
        lastKnownMediaLabel = mediaLabel
        lastLiveActivityUpdateTime = .distantPast

        BatchNotificationManager.shared.requestPermissionLazily()
        guard keepRunningInBackground else { return }

        beginUIKitBackgroundTask()
        startSilentAudioKeepAlive()
        startContinuedProcessingTaskIfAvailable(sessionToken: sessionToken)
    }

    /// Updates the iOS 26 Live Activity (`BGContinuedProcessingTask`) smoothly both on item completion
    /// AND mid-video so iOS sees a continuous progress heartbeat on huge 4K videos!
    func updateProgress(
        completedCount: Int,
        totalCount: Int,
        currentItemProgress: Double,
        savedBytes: Int64,
        paceMode: CompressionPaceMode,
        isCoolingDown: Bool,
        etaText: String?,
        mediaLabel: String,
        forceTitleUpdate: Bool = false
    ) {
        lastKnownCompletedCount = max(0, completedCount)
        lastKnownTotalCount = max(1, totalCount)
        lastKnownItemProgress = min(max(currentItemProgress, 0), 1)
        lastKnownSavedBytes = max(0, savedBytes)
        lastKnownPaceMode = paceMode
        lastKnownCoolingDown = isCoolingDown
        lastKnownETAText = etaText
        lastKnownMediaLabel = mediaLabel

        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *),
           let continuedTask = continuedTaskHolder as? BGContinuedProcessingTask,
           !continuedTaskFinished
        {
            // Scale by 100 units per item so mid-video progress smoothly advances `task.progress`
            let totalUnits = Int64(lastKnownTotalCount) * 100
            let completedUnits = min(
                totalUnits,
                Int64(lastKnownCompletedCount) * 100 + Int64((lastKnownItemProgress * 100.0).rounded())
            )
            continuedTask.progress.totalUnitCount = totalUnits
            continuedTask.progress.completedUnitCount = completedUnits

            let now = Date()
            if forceTitleUpdate || now.timeIntervalSince(lastLiveActivityUpdateTime) >= 1.5 {
                lastLiveActivityUpdateTime = now
                let (title, subtitle) = buildLiveActivityCopy()
                continuedTask.updateTitle(title, subtitle: subtitle)
            }
        }
        #endif
    }

    func stopBatchSession(succeeded: Bool) {
        isSessionActive = false
        activeSessionToken = UUID()
        onSystemExpiration = nil
        stopSilentAudioKeepAlive()
        endUIKitBackgroundTask()
        finishContinuedProcessingTaskIfNeeded(succeeded: succeeded)
    }

    // MARK: - Live Activity Glanceable Copy

    private func buildLiveActivityCopy() -> (title: String, subtitle: String) {
        let fraction = (Double(lastKnownCompletedCount) + lastKnownItemProgress) / Double(max(1, lastKnownTotalCount))
        let pct = min(100, max(0, Int((fraction * 100.0).rounded())))

        let title = lastKnownCoolingDown
            ? L10n.pick("Cooling Down • \(pct)%", ar: "تبريد الجهاز • \(pct)%")
            : L10n.pick("Shrinking \(lastKnownMediaLabel) • \(pct)%", ar: "جارٍ ضغط \(lastKnownMediaLabel) • \(pct)%")

        var parts: [String] = ["\(L10n.num(lastKnownCompletedCount))/\(L10n.num(lastKnownTotalCount))"]
        if lastKnownSavedBytes > 0 {
            parts.append(
                L10n.pick(
                    "Saved \(ByteSizeFormatter.format(lastKnownSavedBytes))",
                    ar: "تم توفير \(ByteSizeFormatter.format(lastKnownSavedBytes))"
                )
            )
        }
        parts.append(lastKnownPaceMode.title)
        if let eta = lastKnownETAText, !eta.isEmpty {
            parts.append(eta)
        }
        return (title, parts.joined(separator: " • "))
    }

    // MARK: - Layer 1: UIKit Background Task + Silent `.mixWithOthers` Audio Keep-Alive

    private func beginUIKitBackgroundTask() {
        endUIKitBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SwipeCleanBatchShrink") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endUIKitBackgroundTask()
            }
        }
    }

    private func endUIKitBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        let idToEnd = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(idToEnd)
    }

    private func startSilentAudioKeepAlive() {
        stopSilentAudioKeepAlive()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }

        do {
            let player = try AVAudioPlayer(data: Self.makeSilentWAVData(), fileTypeHint: AVFileType.wav.rawValue)
            player.volume = 0.0
            player.numberOfLoops = -1
            player.prepareToPlay()
            player.play()
            silentAudioPlayer = player
        } catch {
            return
        }

        audioInterruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard isSessionActive, keepRunningInBackground else { return }
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        switch type {
        case .began:
            silentAudioPlayer?.pause()
        case .ended:
            let shouldResume = optionsRaw.map {
                AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume)
            } ?? true
            if shouldResume {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try? session.setActive(true)
                silentAudioPlayer?.play()
            }
        @unknown default:
            break
        }
    }

    private func stopSilentAudioKeepAlive() {
        if let observer = audioInterruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            audioInterruptionObserver = nil
        }
        if let player = silentAudioPlayer {
            player.stop()
            silentAudioPlayer = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    private static func makeSilentWAVData() -> Data {
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize: UInt32 = sampleRate * UInt32(blockAlign)
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data(capacity: 44 + Int(dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendLE(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: - Layer 2: Hardened iOS 26 `BGContinuedProcessingTask`

    private func startContinuedProcessingTaskIfAvailable(sessionToken: UUID) {
        #if canImport(BackgroundTasks)
        guard #available(iOS 26.0, *) else { return }

        // Read Bundle ID verbatim (case-sensitive!) so it matches BGTaskSchedulerPermittedIdentifiers
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }

        // Strictly require BGTaskSchedulerPermittedIdentifiers to exist AND match this bundle ID so
        // sideloaded builds with rewritten bundle IDs degrade cleanly to Layer 1 instead of crashing!
        guard let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] else {
            return
        }
        let expectedPrefix = "\(bundleID).batch-shrink."
        let hasMatchingWildcard = permitted.contains { entry in
            entry == "\(bundleID).batch-shrink.*" || entry.hasPrefix(expectedPrefix)
        }
        if !hasMatchingWildcard {
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "Background",
                    "BGTaskScheduler identifier mismatch (sideloaded bundle ID \(bundleID)); using audio keep-alive fallback."
                )
            }
            return
        }

        let identifier = "\(bundleID).batch-shrink.\(UUID().uuidString)"
        guard Self.registeredTaskIdentifiers.insert(identifier).inserted else { return }
        continuedTaskFinished = false

        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { [weak self] task in
            let boxed = SendableBGTaskBox(value: task)
            Task { @MainActor [weak self] in
                self?.attachContinuedTask(boxed.value, sessionToken: sessionToken)
            }
        }
        guard registered else { return }

        let (initialTitle, initialSubtitle) = buildLiveActivityCopy()
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: initialTitle,
            subtitle: initialSubtitle
        )
        // Explicit `.queue` strategy (never reference `.default` on `requiredResources` in Xcode 26 SDK)
        request.strategy = .queue

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Fallback try with `.fail` if `.queue` was rejected; still 100% non-fatal
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                let errText = error.localizedDescription
                Task.detached(priority: .utility) {
                    await BatchDiagnosticsLogger.shared.log(
                        category: "Background",
                        "iOS 26 BGContinuedProcessingTask unavailable (\(errText)); Layer 1 keep-alive active."
                    )
                }
            }
        }
        #endif
    }

    #if canImport(BackgroundTasks)
    @available(iOS 26.0, *)
    private func attachContinuedTask(_ task: BGTask, sessionToken: UUID) {
        guard let continuedTask = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        guard isSessionActive && activeSessionToken == sessionToken else {
            continuedTask.setTaskCompleted(success: true)
            return
        }

        // Complete any previously attached task before replacing it
        if continuedTaskHolder != nil {
            finishContinuedProcessingTaskIfNeeded(succeeded: true)
        }

        continuedTaskHolder = continuedTask
        continuedTaskFinished = false

        let totalUnits = Int64(max(1, lastKnownTotalCount)) * 100
        let completedUnits = min(
            totalUnits,
            Int64(lastKnownCompletedCount) * 100 + Int64((lastKnownItemProgress * 100.0).rounded())
        )
        continuedTask.progress.totalUnitCount = totalUnits
        continuedTask.progress.completedUnitCount = completedUnits

        let (title, subtitle) = buildLiveActivityCopy()
        continuedTask.updateTitle(title, subtitle: subtitle)

        continuedTask.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionToken == sessionToken else { return }
                let callback = self.onSystemExpiration
                self.finishContinuedProcessingTaskIfNeeded(succeeded: false)
                callback?()
            }
        }
    }
    #endif

    private func finishContinuedProcessingTaskIfNeeded(succeeded: Bool) {
        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *),
           let continuedTask = continuedTaskHolder as? BGContinuedProcessingTask
        {
            if !continuedTaskFinished {
                continuedTaskFinished = true
                if succeeded {
                    continuedTask.progress.completedUnitCount = continuedTask.progress.totalUnitCount
                }
                continuedTask.setTaskCompleted(success: succeeded)
            }
        }
        #endif
        continuedTaskHolder = nil
    }
}
