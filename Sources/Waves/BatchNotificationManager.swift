import Foundation
import Observation
import UIKit
import UserNotifications

/// Deep-link actions triggered when the user taps an interactive notification button or banner.
enum BatchNotificationRoute: Identifiable, Equatable, Sendable {
    case openTrashQueue
    case openBatchSummary
    case resumeBatch

    var id: String {
        switch self {
        case .openTrashQueue: return "openTrashQueue"
        case .openBatchSummary: return "openBatchSummary"
        case .resumeBatch: return "resumeBatch"
        }
    }
}

private final class NotificationCenterDelegateBridge: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let onAction: @Sendable (String, String) async -> Void

    init(onAction: @escaping @Sendable (String, String) async -> Void) {
        self.onAction = onAction
        super.init()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // Never show noisy banner notifications while the user is actively inside SwipeClean.
        []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionID = response.actionIdentifier
        let categoryID = response.notification.request.content.categoryIdentifier
        await onAction(actionID, categoryID)
    }
}

/// Dedicated, zero-spam notification coordinator for SwipeClean batch & wave shrinking.
///
/// **Hard Anti-Spam Guarantees:**
/// 1. Uses strictly TWO deterministic replacing identifiers (`"swipeclean.batch.live"` and
///    `"swipeclean.batch.result"`) — never piles up duplicate banners on the Lock Screen!
/// 2. NEVER posts any notification while `UIApplication.shared.applicationState == .active`.
/// 3. NEVER posts notifications for routine thermal breathers or silent automatic recoveries.
/// 4. Strict state deduplication + cooldown: `pausedBySystem` can NEVER fire twice in a row.
/// 5. Only 2 events ever play a sound/buzz: Batch Completed & Action Required (Paused by iOS).
/// 6. Optional Silent Milestone Updates (25% / 50% / 75%): OFF by default, `sound = nil`, `.passive` interruption.
/// 7. Registers rich interactive `UNNotificationCategory` buttons wired directly to `ChunkedBatchEngine`.
@MainActor
@Observable
final class BatchNotificationManager {
    static let shared = BatchNotificationManager()

    // Deterministic Replacing Notification Identifiers
    static let liveNotificationID = "swipeclean.batch.live"
    static let resultNotificationID = "swipeclean.batch.result"

    // Interactive Notification Categories
    static let categoryRunning = "SWIPECLEAN_BATCH_RUNNING"
    static let categoryPaused = "SWIPECLEAN_BATCH_PAUSED"
    static let categoryComplete = "SWIPECLEAN_BATCH_COMPLETE"

    // Interactive Notification Action Identifiers
    static let actionPauseBatch = "SWIPECLEAN_ACTION_PAUSE_BATCH"
    static let actionResumeBatch = "SWIPECLEAN_ACTION_RESUME_BATCH"
    static let actionSwitchSteady = "SWIPECLEAN_ACTION_SWITCH_STEADY"
    static let actionStopKeepProgress = "SWIPECLEAN_ACTION_STOP_KEEP_PROGRESS"
    static let actionClearOriginals = "SWIPECLEAN_ACTION_CLEAR_ORIGINALS"
    static let actionViewSummary = "SWIPECLEAN_ACTION_VIEW_SUMMARY"

    private static let silentMilestonesDefaultsKey = "swipeclean_silentMilestoneNotifications"

    /// Optional silent 25% / 50% / 75% milestone updates (OFF by default — zero buzzes overnight).
    var silentMilestonesEnabled: Bool {
        didSet {
            UserDefaults.standard.set(silentMilestonesEnabled, forKey: Self.silentMilestonesDefaultsKey)
        }
    }

    /// Pending deep-link route consumed by `MainTabView` / `CleanHomeView`.
    var pendingRoute: BatchNotificationRoute?

    // Deduplication state
    private enum LastNotifiedKind: Equatable {
        case none
        case milestone(Int)
        case pausedBySystem(batchID: UUID)
        case pausedForFlush(batchID: UUID, completed: Int)
        case completed(batchID: UUID)
    }

    @ObservationIgnored private var lastNotifiedKind: LastNotifiedKind = .none
    @ObservationIgnored private var lastNotificationTime: Date = .distantPast
    @ObservationIgnored private var sentMilestonesByBatchID: [UUID: Set<Int>] = [:]
    @ObservationIgnored private var delegateBridge: NotificationCenterDelegateBridge?
    @ObservationIgnored private var isConfigured = false

    private init() {
        if UserDefaults.standard.object(forKey: Self.silentMilestonesDefaultsKey) != nil {
            self.silentMilestonesEnabled = UserDefaults.standard.bool(forKey: Self.silentMilestonesDefaultsKey)
        } else {
            self.silentMilestonesEnabled = false
        }
    }

    /// Registers delegate & interactive categories once at app launch.
    func configureAtLaunch() {
        guard !isConfigured else { return }
        isConfigured = true
        let bridge = NotificationCenterDelegateBridge { actionID, categoryID in
            await BatchNotificationManager.shared.handleNotificationAction(
                actionID: actionID,
                categoryID: categoryID
            )
        }
        self.delegateBridge = bridge
        let center = UNUserNotificationCenter.current()
        center.delegate = bridge
        registerCategories(clearOriginalsLabel: L10n.t("Clear Originals"))
    }

    /// Re-registers interactive notification categories immediately when the user switches app language.
    func refreshLocalizedCategories() {
        registerCategories(clearOriginalsLabel: L10n.t("Clear Originals"))
    }

    func requestPermissionLazily() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Clears stale pending & delivered `"swipeclean.batch.live"` notifications when user opens app or batch finishes.
    func clearLiveNotifications() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.liveNotificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.liveNotificationID])
    }

    /// Resets per-batch deduplication gates when a brand-new batch starts or resumes actively.
    func resetPauseGateForActiveRun(batchID: UUID) {
        if case .pausedBySystem(let prevID) = lastNotifiedKind, prevID == batchID {
            lastNotifiedKind = .none
        }
        if case .pausedForFlush(let prevID, _) = lastNotifiedKind, prevID == batchID {
            lastNotifiedKind = .none
        }
    }

    func clearBatchState(batchID: UUID) {
        sentMilestonesByBatchID.removeValue(forKey: batchID)
        clearLiveNotifications()
    }

    func consumePendingRoute() -> BatchNotificationRoute? {
        let route = pendingRoute
        pendingRoute = nil
        return route
    }

    // MARK: - 1. Silent Milestone Update (Optional, OFF by default, ZERO sound)

    func notifySilentMilestoneIfEnabled(
        batchID: UUID,
        completedCount: Int,
        totalCount: Int,
        savedBytes: Int64,
        paceMode: CompressionPaceMode,
        mediaNounPlural: String
    ) {
        guard silentMilestonesEnabled else { return }
        guard UIApplication.shared.applicationState != .active else { return }
        guard totalCount >= 8 else { return }

        let pct = Int((Double(completedCount) / Double(max(1, totalCount)) * 100.0).rounded(.down))
        let milestone: Int? = {
            if pct >= 75 { return 75 }
            if pct >= 50 { return 50 }
            if pct >= 25 { return 25 }
            return nil
        }()
        guard let milestone else { return }

        var sent = sentMilestonesByBatchID[batchID] ?? []
        guard !sent.contains(milestone) else { return }
        sent.insert(milestone)
        sentMilestonesByBatchID[batchID] = sent

        // Cooldown gate: never spam even on tiny fast batches
        let now = Date()
        guard now.timeIntervalSince(lastNotificationTime) >= 15 else { return }

        registerCategories(clearOriginalsLabel: L10n.t("Clear Originals"), includeSwitchToSteady: paceMode == .fast)

        let content = UNMutableNotificationContent()
        content.title = L10n.pick(
            "Shrinking \(mediaNounPlural) • \(milestone)%",
            ar: "جارٍ ضغط \(mediaNounPlural) • \(milestone)%"
        )
        let savedStr = savedBytes > 0
            ? L10n.pick(" • Saved \(ByteSizeFormatter.format(savedBytes))", ar: " • تم توفير \(ByteSizeFormatter.format(savedBytes))")
            : ""
        content.body = L10n.pick(
            "\(L10n.num(completedCount)) of \(L10n.num(totalCount)) done\(savedStr) • \(paceMode.title) Pace",
            ar: "اكتمل \(L10n.num(completedCount)) من \(L10n.num(totalCount))\(savedStr) • \(paceMode.title)"
        )
        content.sound = nil // Strictly silent overnight!
        content.interruptionLevel = .passive
        content.categoryIdentifier = Self.categoryRunning

        let request = UNNotificationRequest(
            identifier: Self.liveNotificationID,
            content: content,
            trigger: nil
        )
        lastNotifiedKind = .milestone(milestone)
        lastNotificationTime = now
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 2. Action Required: Paused by iOS (AT MOST ONCE per pause event)

    func notifyBatchPausedBySystem(
        batchID: UUID,
        completedCount: Int,
        totalCount: Int,
        savedBytes: Int64
    ) {
        guard UIApplication.shared.applicationState != .active else { return }

        // Strict deduplication: NEVER fire pausedBySystem twice in a row for the same batch pause!
        if case .pausedBySystem(let prevID) = lastNotifiedKind, prevID == batchID {
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastNotificationTime) < 20,
           case .pausedBySystem = lastNotifiedKind
        {
            return
        }

        let content = UNMutableNotificationContent()
        let countPair = L10n.ltr("\(L10n.num(completedCount)) / \(L10n.num(totalCount))")
        content.title = L10n.pick(
            "Shrinking Paused (\(countPair))",
            ar: "تم إيقاف الضغط مؤقتاً (\(countPair))"
        )
        let savedPrefix = savedBytes > 0
            ? L10n.pick(
                "Saved \(ByteSizeFormatter.format(savedBytes)) so far. ",
                ar: "تم توفير \(ByteSizeFormatter.format(savedBytes)) حتى الآن. "
            )
            : ""
        content.body = L10n.pick(
            "\(savedPrefix)Tap Resume or open SwipeClean to continue.",
            ar: "\(savedPrefix)اضغط استئناف أو افتح SwipeClean للمتابعة."
        )
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = Self.categoryPaused

        let request = UNNotificationRequest(
            identifier: Self.liveNotificationID,
            content: content,
            trigger: nil
        )
        lastNotifiedKind = .pausedBySystem(batchID: batchID)
        lastNotificationTime = now
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 3. Optional Auto-Pause to Flush Originals (AT MOST ONCE per checkpoint)

    func notifyPausedForOriginalsFlush(
        batchID: UUID,
        completedCount: Int,
        totalCount: Int,
        flushableBytes: Int64
    ) {
        guard UIApplication.shared.applicationState != .active else { return }
        if case .pausedForFlush(let prevID, let prevCompleted) = lastNotifiedKind,
           prevID == batchID && prevCompleted == completedCount
        {
            return
        }

        let sizeStr = flushableBytes > 0 ? " (\(ByteSizeFormatter.format(flushableBytes)))" : ""
        let content = UNMutableNotificationContent()
        content.title = L10n.pick(
            "Ready to Clear Originals\(sizeStr)",
            ar: "جاهز لحذف الأصول المضغوطة\(sizeStr)"
        )
        let countPair = L10n.ltr("\(L10n.num(completedCount)) / \(L10n.num(totalCount))")
        content.body = L10n.pick(
            "Paused at \(countPair). Clear originals in Trash Queue, then continue.",
            ar: "توقف عند \(countPair). احذف الأصول من سلة المحذوفات ثم تابع."
        )
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = Self.categoryPaused

        let request = UNNotificationRequest(
            identifier: Self.liveNotificationID,
            content: content,
            trigger: nil
        )
        lastNotifiedKind = .pausedForFlush(batchID: batchID, completed: completedCount)
        lastNotificationTime = Date()
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 4. Batch / Wave Completed (Single Replacing Result Banner)

    func notifyBatchCompleted(
        batchID: UUID,
        shrunkCount: Int,
        skippedCount: Int,
        savedBytes: Int64,
        flushableOriginalsBytes: Int64,
        mediaNounPlural: String
    ) {
        clearLiveNotifications()
        sentMilestonesByBatchID.removeValue(forKey: batchID)

        guard UIApplication.shared.applicationState != .active else { return }
        if case .completed(let prevID) = lastNotifiedKind, prevID == batchID {
            return
        }

        let clearActionTitle = flushableOriginalsBytes > 0
            ? L10n.pick(
                "Clear Originals (\(ByteSizeFormatter.format(flushableOriginalsBytes)))",
                ar: "حذف الأصول (\(ByteSizeFormatter.format(flushableOriginalsBytes)))"
            )
            : L10n.t("Clear Originals")
        registerCategories(clearOriginalsLabel: clearActionTitle)

        let content = UNMutableNotificationContent()
        content.title = savedBytes > 0
            ? L10n.pick(
                "Shrinking Complete • Saved \(ByteSizeFormatter.format(savedBytes))",
                ar: "اكتمل الضغط • تم توفير \(ByteSizeFormatter.format(savedBytes))"
            )
            : L10n.t("Shrinking Complete")

        var bodyParts: [String] = []
        bodyParts.append(
            L10n.pick(
                "\(L10n.num(shrunkCount)) \(mediaNounPlural.lowercased()) shrunk",
                ar: "تم ضغط \(L10n.num(shrunkCount)) من \(mediaNounPlural)"
            )
        )
        if skippedCount > 0 {
            bodyParts.append(
                L10n.pick(
                    "\(L10n.num(skippedCount)) skipped",
                    ar: "تخطّي \(L10n.num(skippedCount))"
                )
            )
        }
        if shrunkCount > 0 {
            bodyParts.append(
                L10n.pick(
                    "Originals ready to clear in Trash Queue.",
                    ar: "الأصول المضغوطة جاهزة للحذف في سلة المحذوفات."
                )
            )
        }
        content.body = bodyParts.joined(separator: " • ")
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = Self.categoryComplete

        let request = UNNotificationRequest(
            identifier: Self.resultNotificationID,
            content: content,
            trigger: nil
        )
        lastNotifiedKind = .completed(batchID: batchID)
        lastNotificationTime = Date()
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Interactive Category Registration

    private func registerCategories(
        clearOriginalsLabel: String,
        includeSwitchToSteady: Bool = true
    ) {
        let pauseAction = UNNotificationAction(
            identifier: Self.actionPauseBatch,
            title: L10n.pick("Pause Batch", ar: "إيقاف مؤقت"),
            options: []
        )
        let switchSteadyAction = UNNotificationAction(
            identifier: Self.actionSwitchSteady,
            title: L10n.pick("Switch to Steady Pace", ar: "التبديل إلى هادئ وآمن"),
            options: []
        )
        let stopKeepAction = UNNotificationAction(
            identifier: Self.actionStopKeepProgress,
            title: L10n.pick("Stop & Keep Progress", ar: "إيقاف مع حفظ التقدم"),
            options: [.destructive]
        )
        let resumeAction = UNNotificationAction(
            identifier: Self.actionResumeBatch,
            title: L10n.pick("Resume Batch", ar: "استئناف"),
            options: [.foreground]
        )
        let clearOriginalsAction = UNNotificationAction(
            identifier: Self.actionClearOriginals,
            title: clearOriginalsLabel,
            options: [.foreground]
        )
        let viewSummaryAction = UNNotificationAction(
            identifier: Self.actionViewSummary,
            title: L10n.pick("View Summary", ar: "عرض الملخص"),
            options: [.foreground]
        )

        let runningActions = includeSwitchToSteady
            ? [pauseAction, switchSteadyAction, stopKeepAction]
            : [pauseAction, stopKeepAction]

        let runningCategory = UNNotificationCategory(
            identifier: Self.categoryRunning,
            actions: runningActions,
            intentIdentifiers: [],
            options: []
        )
        let pausedCategory = UNNotificationCategory(
            identifier: Self.categoryPaused,
            actions: [resumeAction, stopKeepAction],
            intentIdentifiers: [],
            options: []
        )
        let completeCategory = UNNotificationCategory(
            identifier: Self.categoryComplete,
            actions: [clearOriginalsAction, viewSummaryAction],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([
            runningCategory,
            pausedCategory,
            completeCategory
        ])
    }

    // MARK: - Interactive Notification Action Router

    private func handleNotificationAction(actionID: String, categoryID: String) {
        let engine = ChunkedBatchEngine.shared

        switch actionID {
        case Self.actionPauseBatch:
            engine.pauseByUser()

        case Self.actionSwitchSteady:
            engine.switchToSteadyPace()

        case Self.actionStopKeepProgress:
            engine.stopAndKeepProgress()

        case Self.actionResumeBatch:
            pendingRoute = .resumeBatch
            engine.resumeCurrentBatchIfPaused()

        case Self.actionClearOriginals:
            pendingRoute = .openTrashQueue

        case Self.actionViewSummary:
            pendingRoute = .openBatchSummary

        case UNNotificationDefaultActionIdentifier:
            if categoryID == Self.categoryComplete {
                pendingRoute = .openBatchSummary
            } else if categoryID == Self.categoryPaused {
                pendingRoute = .resumeBatch
            }

        default:
            break
        }
    }
}
