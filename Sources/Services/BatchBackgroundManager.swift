import AVFoundation
import Foundation
import Observation
import UIKit
import UserNotifications

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

private struct SendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Manages dual-layer background execution and local notifications strictly while a Batch Shrink
/// job is actively running, and tears everything down completely on finish, pause, or cancel so
/// there is zero idle battery impact.
///
/// - Layer 1: Silent `.mixWithOthers` in-memory WAV `AVAudioPlayer` keep-alive + `beginBackgroundTask`
///   (works reliably on sideloaded builds and never ducks or pauses user music/video apps).
/// - Layer 2: Best-effort iOS 26 `BGContinuedProcessingTask` (silently skipped if registration or
///   submission is not permitted on sideloaded bundle IDs).
@MainActor
@Observable
final class BatchBackgroundManager {
    private static let keepRunningDefaultsKey = "swipeclean_batchKeepRunningInBackground"

    // MARK: - Observed Preference

    /// Persisted toggle shown in Batch Shrink setup (ON by default).
    var keepRunningInBackground: Bool {
        didSet {
            UserDefaults.standard.set(keepRunningInBackground, forKey: Self.keepRunningDefaultsKey)
        }
    }

    // MARK: - Active Session State (Non-Observed)

    @ObservationIgnored private var isSessionActive = false
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var silentAudioPlayer: AVAudioPlayer?
    @ObservationIgnored private var audioInterruptionObserver: NSObjectProtocol?

    // Availability-erased holder for iOS 26 `BGContinuedProcessingTask` (target is iOS 17.0).
    @ObservationIgnored private var continuedTaskHolder: AnyObject?
    @ObservationIgnored private var continuedTaskFinished = false
    @ObservationIgnored private var lastKnownCompletedCount: Int = 0
    @ObservationIgnored private var lastKnownTotalCount: Int = 1
    @ObservationIgnored private var lastKnownSavedBytes: Int64 = 0

    init() {
        if UserDefaults.standard.object(forKey: Self.keepRunningDefaultsKey) != nil {
            self.keepRunningInBackground = UserDefaults.standard.bool(forKey: Self.keepRunningDefaultsKey)
        } else {
            self.keepRunningInBackground = true
        }
    }

    // MARK: - Batch Session Lifecycle

    /// Activates background execution layers (when enabled) and lazily requests notification permission.
    func startBatchSession(totalCount: Int, completedCount: Int, savedBytes: Int64) {
        stopBatchSession(succeeded: false)

        isSessionActive = true
        lastKnownTotalCount = max(1, totalCount)
        lastKnownCompletedCount = max(0, completedCount)
        lastKnownSavedBytes = max(0, savedBytes)

        requestNotificationPermissionLazily()

        guard keepRunningInBackground else { return }

        beginUIKitBackgroundTask()
        startSilentAudioKeepAlive()
        startContinuedProcessingTaskIfAvailable(
            totalCount: lastKnownTotalCount,
            completedCount: lastKnownCompletedCount
        )
    }

    /// Updates progress on the optional iOS 26 continued processing task (no-op if unavailable).
    func updateProgress(completedCount: Int, totalCount: Int, savedBytes: Int64) {
        lastKnownCompletedCount = max(0, completedCount)
        lastKnownTotalCount = max(1, totalCount)
        lastKnownSavedBytes = max(0, savedBytes)

        #if canImport(BackgroundTasks)
        if #available(iOS 26.0, *),
           let continuedTask = continuedTaskHolder as? BGContinuedProcessingTask,
           !continuedTaskFinished
        {
            continuedTask.progress.totalUnitCount = Int64(lastKnownTotalCount)
            continuedTask.progress.completedUnitCount = Int64(min(lastKnownCompletedCount, lastKnownTotalCount))
            let savedLabel = lastKnownSavedBytes > 0
                ? " • \(ByteSizeFormatter.format(lastKnownSavedBytes)) saved"
                : ""
            continuedTask.updateTitle(
                "Shrinking Videos",
                subtitle: "\(lastKnownCompletedCount) of \(lastKnownTotalCount)\(savedLabel)"
            )
        }
        #endif
    }

    /// Tears down all background keep-alive layers immediately so zero power is used when idle/paused/done.
    func stopBatchSession(succeeded: Bool) {
        isSessionActive = false

        stopSilentAudioKeepAlive()
        endUIKitBackgroundTask()
        finishContinuedProcessingTaskIfNeeded(succeeded: succeeded)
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
            // CRITICAL: `.mixWithOthers` ensures switching to X, Instagram, YouTube, or Apple Music
            // never pauses or ducks the user's audio.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }

        let silentWav = Self.makeSilentWAVData()
        do {
            let player = try AVAudioPlayer(data: silentWav, fileTypeHint: AVFileType.wav.rawValue)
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
            // Resume silent keep-alive cleanly once an interruption (e.g., phone call) finishes.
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

    /// Generates a valid 1-second silent PCM WAV (44.1 kHz, 16-bit mono, all zeros) purely in memory.
    private static func makeSilentWAVData() -> Data {
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize: UInt32 = sampleRate * UInt32(blockAlign) // 1.0 second = 88,200 zero bytes
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data(capacity: 44 + Int(dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16))                               // PCM Subchunk1Size
        appendLE(UInt16(1))                                // PCM AudioFormat
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))            // 1.0s silence
        return data
    }

    // MARK: - Layer 2: Best-Effort iOS 26 `BGContinuedProcessingTask`

    private func startContinuedProcessingTaskIfAvailable(totalCount: Int, completedCount: Int) {
        #if canImport(BackgroundTasks)
        guard #available(iOS 26.0, *) else { return }

        let bundleID = Bundle.main.bundleIdentifier ?? "com.swipeclean.app"
        let identifier = "\(bundleID).batch-shrink.\(UUID().uuidString)"
        continuedTaskFinished = false

        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { [weak self] task in
            let boxed = SendableBox(value: task)
            Task { @MainActor [weak self] in
                self?.attachContinuedTask(boxed.value)
            }
        }

        guard registered else {
            // Silently ignore if sideloaded bundle identifier does not match Info.plist permitted prefix.
            return
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: "Shrinking Videos",
            subtitle: "\(completedCount) of \(totalCount) completed"
        )
        request.strategy = .fail

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Non-fatal: Layer 1 Silent Audio Keep-Alive carries the batch smoothly.
        }
        #endif
    }

    #if canImport(BackgroundTasks)
    @available(iOS 26.0, *)
    private func attachContinuedTask(_ task: BGTask) {
        guard let continuedTask = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }

        guard isSessionActive else {
            continuedTask.setTaskCompleted(success: true)
            return
        }

        continuedTaskHolder = continuedTask
        continuedTaskFinished = false
        continuedTask.progress.totalUnitCount = Int64(max(1, lastKnownTotalCount))
        continuedTask.progress.completedUnitCount = Int64(min(lastKnownCompletedCount, lastKnownTotalCount))

        continuedTask.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishContinuedProcessingTaskIfNeeded(succeeded: false)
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

    // MARK: - Local Completion & Pause Notifications

    /// Lazily requests notification authorization the first time a Batch Shrink job starts.
    func requestNotificationPermissionLazily() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Fires an immediate local notification when a batch completes while the app is not active.
    func notifyBatchCompletedIfBackgrounded(shrunkCount: Int, savedBytes: Int64) {
        guard UIApplication.shared.applicationState != .active else { return }

        let content = UNMutableNotificationContent()
        content.title = "Batch Shrink Complete"
        let noun = shrunkCount == 1 ? "video" : "videos"
        content.body = "Shrunk \(shrunkCount) \(noun) • Saved \(ByteSizeFormatter.format(savedBytes)) (review originals in Trash Queue)"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "swipeclean.batch.complete.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Fires a single local notification if iOS interrupts the hardware encoder in the background.
    func notifyBatchPausedByIOS(remainingCount: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Batch Shrink Paused by iOS"
        let noun = remainingCount == 1 ? "video" : "videos"
        content.body = "Open SwipeClean to automatically resume the remaining \(remainingCount) \(noun)."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "swipeclean.batch.paused",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
