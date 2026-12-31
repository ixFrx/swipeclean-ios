import Photos
import SwiftUI
import UIKit

/// Active Wave / Batch Runner UI bound cleanly to `ChunkedBatchEngine.shared`:
/// - **Zero Background GPU Drain:** Completely unmounts `SweepBotView` and animated progress bars
///   while OLED Blackout Mode is active (and `SweepBotView` also pauses automatically on `scenePhase != .active`).
/// - **Live Pace & Thermal Telemetry:** Displays `Steady Pace • Cool` / `Steady Pace • Warm (pacing)` /
///   `Cooling down…` pill, realistic rolling ETA (`~14m left`), current item progress bar, and live Pace switcher.
/// - **Memory-Safe UI Feed:** Shows strictly the last 50 items so 11,000-video runs keep flat RAM.
/// - **Safety Pause & Micro-Flush:** Supports pause/resume, optional auto-pause originals flush, and
///   prominent **`Flush Wave Originals Now (X.XX GB)`** on completion!
struct ActiveWaveRunnerView: View {
    let launch: ActiveWaveLaunch?
    let libraryStore: PhotoLibraryStore
    let onFinishedAll: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var engine = ChunkedBatchEngine.shared
    @State private var isBlackoutActive = false
    @State private var assetForXRay: PHAsset?
    @State private var hasInitializedLaunch = false
    @State private var autoBlackoutTask: Task<Void, Never>?

    private var navTitle: String {
        if !engine.batchTitle.isEmpty { return engine.batchTitle }
        return launch?.title ?? "Shrink Batch"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isBlackoutActive && engine.isRunning {
                    // Unmount animated runner content while in OLED Blackout so GPU draws zero 120Hz frames!
                    oledBlackoutOverlay
                        .transition(.opacity)
                        .zIndex(200)
                } else {
                    if engine.isCompleted {
                        waveVictoryView
                    } else if let reason = engine.pauseReason {
                        pausedStateView(reason: reason)
                    } else {
                        activeRunnerBody
                    }
                }

                if libraryStore.isPerformingDeletion || engine.isFlushingOriginals {
                    SweepBotActiveOverlay(
                        title: "Flushing Wave Originals…",
                        subtitle: "Confirm deletion in Apple Photos to free temporary space immediately."
                    )
                    .transition(.opacity)
                    .zIndex(250)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: isBlackoutActive)
            .animation(.easeInOut(duration: 0.2), value: engine.thermalGuard.isCoolingDown)
            .simultaneousGesture(
                TapGesture().onEnded {
                    if !isBlackoutActive {
                        scheduleAutoOLEDBlackoutIfNeeded()
                    }
                }
            )
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar(isBlackoutActive ? .hidden : .visible, for: .navigationBar)
            .statusBarHidden(isBlackoutActive)
            .persistentSystemOverlays(isBlackoutActive ? .hidden : .automatic)
            .toolbar {
                if engine.isRunning && !isBlackoutActive {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            HapticsManager.shared.buttonTap()
                            isBlackoutActive = true
                        } label: {
                            Image(systemName: "moon.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .accessibilityLabel("Enable OLED Blackout Mode")
                    }
                } else if !engine.isRunning && !isBlackoutActive {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") {
                            engine.resetIdleIfDismissedAfterCompletion()
                            onFinishedAll()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(engine.isRunning)
        .sheet(
            isPresented: Binding(
                get: { assetForXRay != nil },
                set: { if !$0 { assetForXRay = nil } }
            )
        ) {
            if let asset = assetForXRay {
                MediaXRayInspectorView(asset: asset, libraryStore: libraryStore)
            }
        }
        .onAppear {
            engine.isRunnerVisible = true
            if !hasInitializedLaunch {
                hasInitializedLaunch = true
                engine.attachLibraryStore(libraryStore)
                if let launch {
                    engine.start(launch: launch, store: libraryStore)
                }
            }
            UIApplication.shared.isIdleTimerDisabled = engine.isRunning
            scheduleAutoOLEDBlackoutIfNeeded()
        }
        .onDisappear {
            engine.isRunnerVisible = false
            cancelAutoOLEDBlackoutTimer()
            if !engine.isRunning {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        .onChange(of: engine.isRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
            if !running {
                cancelAutoOLEDBlackoutTimer()
                if isBlackoutActive {
                    isBlackoutActive = false
                }
            } else {
                scheduleAutoOLEDBlackoutIfNeeded()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                UIApplication.shared.isIdleTimerDisabled = engine.isRunning
                scheduleAutoOLEDBlackoutIfNeeded()
            } else {
                cancelAutoOLEDBlackoutTimer()
            }
        }
        .onChange(of: assetForXRay?.localIdentifier) { _, _ in
            scheduleAutoOLEDBlackoutIfNeeded()
        }
        .onChange(of: isBlackoutActive) { _, blackout in
            if blackout {
                cancelAutoOLEDBlackoutTimer()
            } else {
                scheduleAutoOLEDBlackoutIfNeeded()
            }
        }
    }

    // MARK: - Active Runner View (Live Pace Telemetry + ETA + Last 50 Activity Feed)

    private var activeRunnerBody: some View {
        let displayIndex = min(engine.completedCount + 1, max(engine.totalCount, 1))
        let pillAccent: Color = {
            if engine.thermalGuard.isCoolingDown || engine.thermalGuard.isHot { return OLEDTheme.amberAccent }
            if engine.thermalGuard.isWarm { return OLEDTheme.amberAccent }
            return engine.paceMode == .steady ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent
        }()

        return VStack(spacing: 14) {
            Spacer(minLength: 2)

            // Live Pace + Thermal Telemetry Pill + ETA
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: engine.thermalGuard.isCoolingDown ? "thermometer.snowflake" : engine.paceMode.systemImage)
                        .font(.caption2.weight(.bold))
                    Text(engine.liveStatusPillText)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(pillAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(pillAccent.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(pillAccent.opacity(0.32), lineWidth: 0.8))

                Spacer(minLength: 4)

                if let eta = engine.formattedETA {
                    Label(eta, systemImage: "clock")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.elevatedSurface, in: Capsule())
                }

                // Quick live pace toggle (Steady <-> Fast) without stopping the queue
                Button {
                    HapticsManager.shared.buttonTap()
                    engine.setPaceMode(engine.paceMode == .steady ? .fast : .steady)
                } label: {
                    Text(engine.paceMode == .steady ? "Go Fast" : "Go Steady")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.cyanAccent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if engine.thermalGuard.isCoolingDown {
                VStack(spacing: 10) {
                    SweepBotView(mood: .coolingDown, size: 112, isAnimationPaused: isBlackoutActive)

                    HStack(spacing: 8) {
                        Image(systemName: "thermometer.snowflake")
                            .foregroundStyle(OLEDTheme.amberAccent)
                        Text("Cooling iPhone to stay smooth…")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OLEDTheme.amberAccent.opacity(0.15), in: Capsule())

                    Text("Checking temperature every 5s. Will automatically resume once cool.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.06, green: 0.09, blue: 0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.35), lineWidth: 1))
            }

            VStack(spacing: 13) {
                HStack(spacing: 12) {
                    if !engine.thermalGuard.isCoolingDown {
                        SweepBotView(mood: .miniActive, size: 52, isAnimationPaused: isBlackoutActive)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Processing \(displayIndex.formatted()) of \(max(engine.totalCount, 1).formatted())")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                        Text(libraryStore.compressionSettings.summaryTag(for: engine.mediaScope))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                            .lineLimit(1)
                    }

                    Spacer()

                    Text("\(Int((engine.overallFraction * 100.0).rounded()))%")
                        .font(.subheadline.weight(.heavy).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }

                ProgressView(value: engine.overallFraction)
                    .tint(OLEDTheme.emeraldAccent)

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(engine.currentPhaseLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(min(max(engine.currentItemProgress, 0), 1) * 100))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }

                    ProgressView(value: min(max(engine.currentItemProgress, 0), 1))
                        .tint(OLEDTheme.cyanAccent)

                    if !engine.currentItemMetaTag.isEmpty {
                        Text(engine.currentItemMetaTag)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            .padding(15)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

            // Compact Aggregate Stats + Rolling Space Saved Counter
            VStack(spacing: 8) {
                HStack {
                    Label("Net Space Saved", systemImage: "internaldrive.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                    Spacer()
                    Text(ByteSizeFormatter.format(engine.totalSavedBytes))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .contentTransition(.numericText())
                }

                HStack(spacing: 14) {
                    Label("\(engine.shrunkCount.formatted()) shrunk", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    if engine.skippedCount > 0 {
                        Label("\(engine.skippedCount.formatted()) skipped", systemImage: "minus.circle")
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    if engine.failedCount > 0 {
                        Label("\(engine.failedCount.formatted()) failed", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(OLEDTheme.amberAccent)
                    }
                    Spacer()
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .padding(14)
            .background(Color(red: 0.075, green: 0.105, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.32), lineWidth: 1))

            // Capped Last-50 Recent Activity Feed (Zero Unbounded RAM Growth!)
            if !engine.recentRecords.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if engine.completedCount > 50 {
                        Text("RECENT ACTIVITY (LAST 50 OF \(engine.completedCount.formatted()))")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 2)
                    }

                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 8) {
                            ForEach(engine.recentRecords.reversed()) { record in
                                recordRow(record)
                            }
                        }
                    }
                    .frame(maxHeight: 195)
                }
            }

            Spacer(minLength: 4)

            VStack(spacing: 10) {
                Text(
                    engine.backgroundManager.autoOLEDBlackoutEnabled
                        ? "Screen stays awake • Auto OLED Blackout after 30s idle • Tap moon anytime."
                        : (engine.backgroundManager.keepRunningInBackground
                            ? "Screen stays awake • Tap the moon icon for zero-glow OLED Blackout."
                            : "Screen stays awake while shrinking 1 asset at a time.")
                )
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        engine.pauseByUser()
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        HapticsManager.shared.buttonTap()
                        engine.stopAndKeepProgress()
                    } label: {
                        Text("Stop & Keep")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(OLEDTheme.coralAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
    }

    // MARK: - Paused States (User / iOS Interruption / Safety Originals Flush)

    private func pausedStateView(reason: BatchPauseReason) -> some View {
        let resumeNumber = min(max(1, engine.totalCount), engine.currentIndex + 1)

        return ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                Spacer(minLength: 10)

                SweepBotView(mood: .idle, size: 126)

                VStack(spacing: 8) {
                    Text(pausedHeadline(for: reason))
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(pausedDescription(for: reason, resumeNumber: resumeNumber))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                }

                // Progress Snapshot Card
                VStack(spacing: 8) {
                    HStack {
                        Text("Progress")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text("\(engine.completedCount.formatted()) / \(engine.totalCount.formatted())")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    if engine.totalSavedBytes > 0 {
                        HStack {
                            Text("Net Saved So Far")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            Text(ByteSizeFormatter.format(engine.totalSavedBytes))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        }
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                if let flushMsg = engine.flushStatusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(flushMsg)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(Color(red: 0.08, green: 0.12, blue: 0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                VStack(spacing: 10) {
                    // Show prominent Flush Originals button when paused for flush OR when many originals accumulated
                    if engine.flushableOriginalsCount > 0 && !engine.hasFlushedCurrentOriginals {
                        Button {
                            HapticsManager.shared.buttonTap()
                            Task { await engine.flushWaveOriginalsNow() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash.fill")
                                let sizeStr = engine.flushableOriginalsBytes > 0
                                    ? " (\(ByteSizeFormatter.format(engine.flushableOriginalsBytes)))"
                                    : " (\(engine.flushableOriginalsCount.formatted()))"
                                Text("Flush Originals Now\(sizeStr)")
                                    .font(.headline.weight(.bold).monospacedDigit())
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        HapticsManager.shared.buttonTap()
                        engine.resumeCurrentBatchIfPaused()
                    } label: {
                        Label("Resume from #\(resumeNumber.formatted()) (\(engine.remainingCount.formatted()) left)", systemImage: "play.fill")
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(OLEDTheme.cyanAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticsManager.shared.buttonTap()
                        engine.stopAndKeepProgress()
                    } label: {
                        Text("Finish Here & Keep Progress")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        HapticsManager.shared.buttonTap()
                        engine.cancelAndClearQueue()
                        if engine.completedCount == 0 {
                            onFinishedAll()
                            dismiss()
                        }
                    } label: {
                        Text("Clear Unfinished Queue")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(22)
        }
    }

    private func pausedHeadline(for reason: BatchPauseReason) -> String {
        switch reason {
        case .pausedByUser:
            return "Batch Paused"
        case .pausedBySystem:
            return "Shrinking Paused by iOS"
        case .pausedForOriginalsFlush:
            return "Checkpoint • Clear Originals"
        case .interruptedCrashRecovery:
            return "Resuming Interrupted Batch"
        }
    }

    private func pausedDescription(for reason: BatchPauseReason, resumeNumber: Int) -> String {
        switch reason {
        case .pausedByUser:
            return "Your progress is safely saved. Resume from item #\(resumeNumber.formatted()) whenever you're ready."
        case .pausedBySystem:
            let processPhrase: String = {
                switch engine.category {
                case .videos: return "background video encoding"
                case .screenRecordings: return "background screen recording compression"
                case .screenshots: return "background screenshot compression"
                case .photosAndRAW: return "background photo compression"
                case .files: return "background media compression"
                }
            }()
            return "iOS paused \(processPhrase) to manage device resources. Zero completed items were lost — tap below to continue cleanly."
        case .pausedForOriginalsFlush:
            return "Auto-pause limit reached so temporary storage stays lean. Flush completed originals to Recently Deleted, then continue!"
        case .interruptedCrashRecovery:
            return "All completed items were saved safely on disk. Tap below to pick up right at item #\(resumeNumber.formatted())."
        }
    }

    // MARK: - Overnight Auto OLED Blackout (30s Inactivity Timer)

    private func cancelAutoOLEDBlackoutTimer() {
        autoBlackoutTask?.cancel()
        autoBlackoutTask = nil
    }

    private func scheduleAutoOLEDBlackoutIfNeeded() {
        cancelAutoOLEDBlackoutTimer()
        guard engine.isRunning,
              engine.backgroundManager.autoOLEDBlackoutEnabled,
              !isBlackoutActive,
              assetForXRay == nil,
              scenePhase == .active
        else {
            return
        }

        autoBlackoutTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  engine.isRunning,
                  engine.backgroundManager.autoOLEDBlackoutEnabled,
                  !isBlackoutActive,
                  assetForXRay == nil,
                  scenePhase == .active
            else {
                return
            }
            withAnimation(.easeInOut(duration: 0.45)) {
                isBlackoutActive = true
            }
        }
    }

    // MARK: - OLED Blackout Overlay (Pure `#000000`, Zero Heavy Animations!)

    private var oledBlackoutOverlay: some View {
        let displayIndex = min(engine.completedCount + 1, max(engine.totalCount, 1))
        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                if engine.thermalGuard.isCoolingDown {
                    Text("Cooling iPhone…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OLEDTheme.amberAccent.opacity(0.55))
                }
                Text("Shrinking \(displayIndex.formatted()) of \(max(engine.totalCount, 1).formatted()) • \(ByteSizeFormatter.format(engine.totalSavedBytes)) saved")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .multilineTextAlignment(.center)

                let etaBit = engine.formattedETA.map { " • \($0)" } ?? ""
                Text("\(engine.liveStatusPillText)\(etaBit) • Tap anywhere to wake")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.24))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
        }
        .contentShape(Rectangle())
        .onTapGesture { isBlackoutActive = false }
    }

    // MARK: - Wave Victory View with Per-Wave Micro-Flush Button

    private var waveVictoryView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    SweepBotView(mood: .celebrating, size: 170)

                    Text("Batch Complete!")
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    Text("\(ByteSizeFormatter.formatHero(engine.totalSavedBytes)) Net Saved")
                        .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText())

                    if engine.totalBeforeBytes > 0 && engine.totalAfterBytes > 0 {
                        Text("\(ByteSizeFormatter.format(engine.totalBeforeBytes)) → \(ByteSizeFormatter.format(engine.totalAfterBytes))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.84))
                    }

                    HStack(spacing: 14) {
                        Label("\(engine.shrunkCount.formatted()) shrunk", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.88))
                        if engine.skippedCount > 0 {
                            Label("\(engine.skippedCount.formatted()) skipped", systemImage: "minus.circle")
                                .foregroundStyle(.white.opacity(0.58))
                        }
                        if engine.failedCount > 0 {
                            Label("\(engine.failedCount.formatted()) failed", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(OLEDTheme.amberAccent)
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 16)
                .background(Color(red: 0.075, green: 0.10, blue: 0.105), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.42), lineWidth: 1))

                // PER-WAVE MICRO-FLUSH BUTTON
                if engine.flushableOriginalsCount > 0 && !engine.hasFlushedCurrentOriginals {
                    Button {
                        HapticsManager.shared.buttonTap()
                        Task { await engine.flushWaveOriginalsNow() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash.fill")
                            let sizeStr = engine.flushableOriginalsBytes > 0
                                ? " (\(ByteSizeFormatter.format(engine.flushableOriginalsBytes)))"
                                : " (\(engine.flushableOriginalsCount.formatted()))"
                            Text("Flush Originals Now\(sizeStr)")
                                .font(.headline.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else if let flushStatusMessage = engine.flushStatusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(flushStatusMessage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity)
                    .background(Color(red: 0.08, green: 0.12, blue: 0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    engine.resetIdleIfDismissedAfterCompletion()
                    onFinishedAll()
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                if !engine.recentRecords.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        let headerSuffix = engine.completedCount > 50 ? " (LAST 50)" : ""
                        Text("RECENT RESULTS\(headerSuffix) • TAP (i) FOR X-RAY")
                            .font(.caption2.weight(.bold))
                            .tracking(0.7)
                            .foregroundStyle(.white.opacity(0.45))

                        ForEach(engine.recentRecords.reversed()) { record in
                            recordRow(record)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func recordRow(_ record: PersistedBatchRecord) -> some View {
        HStack(spacing: 10) {
            switch record.outcome {
            case .saved(let orig, let comp, let fps):
                let savedB = max(0, orig - comp)
                let pct = orig > 0 ? Int((Double(savedB) / Double(orig) * 100.0).rounded()) : 0
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        record.mediaKind == .video
                            ? "\(record.resolutionTag) • \(ByteSizeFormatter.formatDuration(record.duration)) • \(Int(fps.rounded())) fps"
                            : "\(record.resolutionTag) • HEIC"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    Text("\(ByteSizeFormatter.format(orig)) → \(ByteSizeFormatter.format(comp)) (-\(pct)%)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                Text("-\(ByteSizeFormatter.format(savedB))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)

            case .skipped(let reason):
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.white.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.resolutionTag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Skipped • \(reason)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()

            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(OLEDTheme.amberAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(record.resolutionTag) • Failed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer()
            }

            Button {
                if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [record.id], options: nil).firstObject {
                    assetForXRay = asset
                }
            } label: {
                Image(systemName: "info.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(4)
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
