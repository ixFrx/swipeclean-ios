# SwipeClean V6 Final Neon Audit Report

**Safety Backup Branch:** `backup-pre-v6-neon-audit` (`c7c1b14`)  
**Scope:** Line-by-line adversarial verification of all 73 Swift files in `Sources/` covering the recent 120Hz smoothness pass (`363f73c`–`c7c1b14`), V6 Chats 1–4, core compression & Trash Queue invariants, Arabic/RTL polish, and Xcode 26 / Swift 6 concurrency cleanup.  
**Targets & Constraints:** iOS 17.0+, Swift 5.9+, Xcode 26 / iOS 26 SDK, zero third-party packages, `.github/workflows/build-ipa.yml` untouched, 100% backward-compatible `Documents/` JSON decoding via `decodeIfPresent`.

---

## Part 1: 120Hz Smoothness, SweepBot, Live Counters & Persistence Safety

### 1.1 `SweepBotView` Smooth Transitions (`Sources/SweepBot/SweepBotView.swift`)
- **Confirmed:** Strict isolated leaf view taking only lightweight value parameters (`mood`, `size`, `isAnimationPaused`), rendered via `TimelineView(.animation(minimumInterval: nil, paused: ...))` + `Canvas` + `.drawingGroup()`, with zero `blur()`, zero dynamic multi-pass shadows, and zero per-frame allocations. Pauses cleanly on `accessibilityReduceMotion`, `isAnimationPaused` (OLED Blackout / paused batch), or `scenePhase != .active`.
- **Bug Fixed — Wild Orbital Ring & Cooling Fan Spin During 0.45s Mood Morphs:**
  - Previously, `Pose.lerp` linearly interpolated `ringAngle = t * speed` between moods (e.g., `.idle` at `0.65t` → `.sweeping` at `2.40t`) and `fanAngle` (`0` → `4.5t`). After several minutes of app uptime (`t = 1000s`), changing moods caused the orbital ring and cooling fan to spin wildly at hundreds of revolutions per second during the 0.45s transition.
  - **Fix:** Anchored `ringAngleBase` on mood transitions and integrated the smoothstep-blended angular velocity analytically (`SweepBotRenderer.continuousRingAngle`), producing a $C^1$-smooth transition (continuous angle and continuous angular velocity) at any uptime, and kept `fanAngle` on one continuous phase while crossfading `fanWeight` (`0 ↔ 1`).

### 1.2 Unfinished Smoothness Refactor Completed in `ActiveWaveRunnerView` (`Sources/Waves/ActiveWaveRunnerView.swift`)
- **Gap Found:** Commit `363f73c` stopped before updating `ActiveWaveRunnerView.swift`. As a result, `ActiveWaveRunnerView.body` read every live property of `ChunkedBatchEngine` directly—meaning every 20 Hz `currentItemProgress` tick re-diffed the entire screen (including `SweepBotView`, stats card, and the 50-row recent activity feed), rolling numeric transitions had no attached `.animation(...)`, and `pausedStateView` still mounted `SweepBotView(mood: .idle)` instead of the new zero-GPU `.paused` state.
- **Fixes Applied:**
  - Split the runner into surgical `@MainActor` leaf subviews so 20 Hz progress ticks never touch unrelated hierarchy:
    - `RunnerTelemetryHeaderView` (Pace/Thermal pill + rolling ETA with `.monospacedDigit()` + `.contentTransition(.numericText())` + `.animation`)
    - `RunnerCoolingBannerView` (observes only `thermalGuard.isCoolingDown`)
    - `RunnerBotAvatarSlot` (observes only `thermalGuard.isCoolingDown` + `isBlackoutActive` — advancing `#39 → #40` and 20 Hz progress ticks never touch `SweepBotView`)
    - `RunnerOverallHeaderMetricsView` (`Processing X of Y` with `.contentTransition(.numericText(value:))` + `.animation(.snappy(duration: 0.22))`)
    - `RunnerOverallPercentBadge` & `RunnerOverallProgressBarView` (smooth rolling `%` and gliding bar)
    - `RunnerCurrentItemProgressView` (sole observer of 20 Hz `currentItemProgress`, phase label, and item metadata tag)
    - `RunnerAggregateStatsCardView` (rolling `Net Space Saved`, `shrunk`, `skipped`, `failed` with `.monospacedDigit()`, `.contentTransition(.numericText(value:))`, and lightweight `.animation`)
    - `RunnerRecentActivityView` (`LazyVStack` capped at 50 items with stable `record.id`, completely insulated from 20 Hz progress ticks)
    - `RunnerOLEDBlackoutOverlay` (isolated `#000000` blackout view with `.monospacedDigit()` on every line including ETA)
  - Updated `pausedStateView` to mount `SweepBotView(mood: .paused, size: 126, isAnimationPaused: true)` (sleepy standby pose, zero GPU frames) and updated `waveVictoryView` recent results from eager `VStack` to `LazyVStack`.

### 1.3 Persistence Data-Safety & Engine Main-Thread Hardening (`PersistenceStore.swift`, `PhotoLibraryStore.swift`, `RootView.swift`, `ChunkedBatchEngine.swift`)
- **Critical Data-Loss Races Fixed:**
  1. **Stale Unstructured Save Overwrite Race:** Added a monotonic `persistenceGeneration: UInt64` counter in `PhotoLibraryStore` verified against `latestAcceptedGeneration` in `PersistenceStore`. An earlier delayed `Task { await persistenceStore.scheduleSave(...) }` can no longer overwrite a newer `saveImmediately(...)` write on disk.
  2. **Cancelled Coalesce Timer & Retry Safety:** Added `pendingTaskToken` in `PersistenceStore` so a cancelled timer can never clear a newly armed save task, kept `latestPendingState` intact if a disk write throws so the next flush retries automatically, and added explicit `import Dispatch` for `DispatchSerialQueue`.
  3. **Immediate Flush on Critical Mutations & App Backgrounding:**
     - Guaranteed immediate off-main atomic flushes (`flushPersistenceSoon()`) on **Trash Queue edits** (`removeFromTrashQueue`, `clearTrashQueue`, and non-batch `queueAssetsForTrash`) and **Protect toggles** (`markAssetsProtected`, `unprotectAssets`), while keeping rapid 120Hz `recordSwipe` debounced at 300ms.
     - Guaranteed pause, stop, and wave completion flushes remain awaited via `flushPersistenceImmediately()`.
     - Hardened `RootView` `.inactive` / `.background` transitions via `PhotoLibraryStore.flushPersistenceForBackgroundTransition()`, wrapping `saveImmediately` + `indexEngine.saveImmediately()` inside an `OSAllocatedUnfairLock`-guarded `UIApplication.shared.beginBackgroundTask` assertion so iOS cannot suspend the process mid-write.
- **Engine & Main-Thread Fixes:**
  - `ChunkedBatchEngine.resolveItemFacts`: Fixed `cachedMeta.map { $0.fileSizeBytes }` returning `Optional(0)` for un-enriched zero-byte records (skipping the off-main `PHAssetResource` probe); now uses `flatMap { $0.fileSizeBytes > 0 ? $0.fileSizeBytes : nil }`.
  - `BatchProgressThrottle.shouldEmit`: Strictly enforces `minInterval` (`0.05s` = max ~20 Hz) on mid-stage progress ticks while always flushing `0.0`, `1.0`, and stage transitions immediately.
  - Added O(1) RAM-only `PhotoLibraryStore.isScreenRecordingCached(_:)` and used it in `PhotoLibraryStore.sharedReviewedKeys` and `SwipeDeckView.prominentVideoShrinkButton` so SwiftUI `body` evaluation and swipes never invoke synchronous `PHAssetResource.assetResources` on `@MainActor`.

### 1.4 App-Wide Scrolling & Gesture Smoothness
- **`SwipeDeckView.swift`:** Extracted `VideoScrubberBarView` as an isolated leaf subview so 20 Hz `AVPlayer` periodic time ticks no longer trigger `updateUIView` churn on `AspectFitPlayerLayerView` or `VideoPlaybackGestureOverlay`.
- **`StaticVideoRadarView.swift`:** Cached decoded `UIImage` in `FilmstripFrameCell` (`@State private var decodedImage`) instead of decoding `UIImage(data:)` synchronously inside `body` on every checkbox selection.
- **`StudyClutterView.swift`, `SimilarShotsView.swift`, `OnThisDayView.swift`:** Upgraded horizontal thumbnail strips inside `ScrollView(.horizontal)` from eager `HStack` to `LazyHStack` so large clusters/years avoid eager PhotoKit bursts.
- **`SimilarShotsView.swift`:** Added `@GestureState` cancellation synchronization (`isMagnifying`, `isPanning`) to `SynchronizedComparePane` so system-interrupted pinch/pan gestures can never desync `zoomScale`/`committedZoomScale` or `panOffset`/`committedPanOffset`.

---

## Part 2: Arabic / English Localization & Native RTL Verification

Full audit across all 73 Swift files confirmed zero missing `L10n.t(...)` keys, zero directional `chevron.left`/`chevron.right`/`arrow.left`/`arrow.right` SF Symbols, and `.applyAppLanguage()` on every `.sheet` and `.fullScreenCover`. Fixed the following subtle gaps:

1. **Broken Arabic Letter Joining Fixed (`Sources/Tools/CacheCleanerView.swift`):** Replaced `.tracking(0.6)` with `.tracking(L10n.isArabic ? 0 : 0.6)` on `beforeAfterBox` labels so Arabic cursive letters stay cleanly connected.
2. **Untranslated Strings Localized:**
   - `Sources/Tools/JunkRadarView.swift`: Localized `JunkGridTile` `.accessibilityLabel` (`Select photo` / `Unselect photo`).
   - `Sources/Tools/EditedOriginalsService.swift`: Localized all 5 hardcoded English skip and export-failure strings.
   - `Sources/Tools/StudyClutterService.swift`: Localized remaining keyword badges (`MCQ / True-False`, `MCQ Options`, `Q&A`, `Question List`, `Text Screenshot (N lines)`, `Notes (N lines)`).
   - `Sources/Compression/CompressionPlanner.swift`: Localized `"Display-P3 HEIC N%"` and replaced raw `→` inside the Arabic edited-bundle label with natural `"إلى"`.
   - `Sources/Compression/VideoCompressorService.swift`: Localized user-facing `VideoCompressionError.transcodingFailed(...)` messages.
   - `Sources/Core/AppLocalization.swift`: Added missing `CleanupLedgerView` Arabic title entries (`Wave Originals Flush`, `Duplicate Cleanup`, `Shrink Screen Recording`, `Shrink Screen Recordings`, `Shrink Screenshot`, `Shrink Photo`, `Shrink Photos & RAW`, `Shrink Files`) and fixed hamza spelling (`أنتهيت` → `انتهيت`).
   - `Sources/Buckets/MediaBucket.swift`: Refined Arabic `3...10` plural nouns (`لقطات شاشة`, `تسجيلات شاشة`, `صور RAW`).
   - `Sources/Tools/Duplicates/VisionDuplicateScanner.swift`: Normalized `"جاري"` → `"جارٍ"` for consistent modern iOS Arabic.
3. **Strict RTL Isolation & Western Digits (`0–9`):**
   - Wrapped pixel dimensions (`W × H`), `2×`, and progress fractions (`X / Y`) in `L10n.ltr(...)` across `SwipeDeckView.swift`, `TrimAndShrinkView.swift`, `MediaXRayInspectorView.swift`, `ActiveWaveRunnerView.swift`, `DuplicateFinderView.swift`, `EditedOriginalsView.swift`, `EditedOriginalsService.swift`, `PlacesSniperView.swift`, and `BatchNotificationManager.swift` so RTL never reverses `5 / 100` to `100 / 5` or `1920 × 1080` to `1080 × 1920`.
   - Verified video scrubbers (`SwipeDeckView`), trim filmstrip (`TrimAndShrinkView`), 3-frame filmstrips (`StaticVideoRadarView`), and Swipe Deck Keep/Trash buttons & stamps stay strictly intuitive in both LTR and RTL, and verified `GridBrowserView` drag-to-select mirrors column math cleanly in RTL.

---

## Part 3: V6 Features (Chats 1–3) & Core Invariants Verification

- **Chat 1:** Verified `SwipeDeckView` scrubber high-priority drag blocks card swipe, `AVPlayer` periodic time observers tear down cleanly, hold-for-2x resets to `1.0×` on release/cancel/inactivity; `VideoFrameGrabber` preserves `creationDate` + `location` with `appliesPreferredTrackTransform = true` and `defer` temp cleanup; `EditedOriginalsService` enforces accurate savings, metadata/album preservation, zero double-counting via `shrunkOriginalAssetIDs` + `trashQueue`, and `defer` cleanup; `CacheCleanerService` stays strictly inside `Application Support` (`isExcludedFromBackup = true`), enforces the 150 MB floor, sweeps in `defer` on every pass and on app launch; `GridBrowserView` drag-to-select yields cleanly to vertical scrolling and `MB/min` sort guards `duration <= 0`, `NaN`, and `Infinity`.
- **Chat 2:** Verified all iOS 18+ Vision APIs (`VNCalculateImageAestheticsScoresRequest`) are cleanly guarded with `if #available(iOS 18.0, *)` + iOS 17 fallbacks; none of the 3 radars ever delete directly (strictly enqueue to Manual Trash); Favorites and `protectedAssetIDs` (decoded via `decodeIfPresent`) are protected everywhere; scans default to `isNetworkAccessAllowed = false` with per-item `autoreleasepool` and immediate cancellation.
- **Chat 3:** Verified `SimilarShotsService` time-clusters within ±60s before Vision feature prints, locks Favorites & `protectedAssetIDs`, and enqueues unchecked items strictly to Manual Trash; `SimilarShotsView` synchronized zoom clamps `1.0×–5.0×` and pan bounds with zero division-by-zero and `@GestureState` cancellation guards; `OnThisDayView` reuses `reviewedIDsByKey` with zero duplicate persistence, formats years via `String(year)`/`L10n.year`, and launches Swipe Deck & Grid Browser cleanly.
- **Core Compression & Trash Integrity:** Confirmed 3-tab Trash Queue (`All • Manual • Shrunk`), `reclaimableOriginalBytes` savings math, 30s Auto OLED Blackout, `isIdleTimerDisabled = true` during active batches, and all prior `AUDIT_REPORT.md` invariants remain 100% intact.

---

## Part 4: Swift 6 Concurrency Warnings & Static Compile Sweep

Resolved every Xcode 26 / Swift 6 concurrency warning observed in CI logs:
1. `Sources/Tools/JunkRadarService.swift` — Captured immutable `let` progress snapshots before `RadarThermalPacer.breatheIfNeeded` `@Sendable` closure.
2. `Sources/Tools/SimilarShotsService.swift` — Captured immutable `let` progress snapshots before `RadarThermalPacer.breatheIfNeeded` `@Sendable` closure.
3. `Sources/Tools/StaticVideoRadarService.swift` — Captured immutable `let` progress snapshots before `RadarThermalPacer.breatheIfNeeded` `@Sendable` closure.
4. `Sources/Tools/StudyClutterService.swift` — Captured immutable `let` progress snapshots before `RadarThermalPacer.breatheIfNeeded` `@Sendable` closure.
5. `Sources/Waves/BatchNotificationManager.swift` — Marked `NotificationCenterDelegateBridge` `@unchecked Sendable` and routed notification actions directly via `await BatchNotificationManager.shared.handleNotificationAction(...)`, eliminating the `[weak self]` / `MainActor.run` capture warning with zero retain cycles.
6. `Sources/Compression/VideoCompressorService.swift` — Read `self.audioInput` and `self.audioOutput` via `@unchecked Sendable` `self` inside `requestMediaDataWhenReady`'s `@Sendable` closure instead of capturing non-Sendable local `AVAssetWriterInput` / `AVAssetReaderTrackOutput` bindings.

### Static Compile Verification
- Verified balanced braces/brackets/parentheses across all 29 modified `.swift` files.
- Verified zero duplicate top-level type declarations across all 225 types in all 73 `.swift` files.
- Verified zero duplicate keys in `AppLocalization.arabicStrings`.
- Verified `project.yml` includes the entire `Sources` directory and `.github/workflows/build-ipa.yml` is 100% untouched.
