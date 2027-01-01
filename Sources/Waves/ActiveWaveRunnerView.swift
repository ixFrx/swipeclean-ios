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
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var engine = ChunkedBatchEngine.shared
    @State private var isBlackoutActive = false
    @State private var assetForXRay: PHAsset?
    @State private var hasInitializedLaunch = false
    @State private var autoBlackoutTask: Task<Void, Never>?

    private var navTitle: String {
        if !engine.batchTitle.isEmpty { return L10n.localizeBucketTitle(engine.batchTitle) }
        if let t = launch?.title, !t.isEmpty { return L10n.localizeBucketTitle(t) }
        return L10n.pick("Shrink Batch", ar: "دفعة الضغط")
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isBlackoutActive && engine.isRunning {
                    // Unmount animated runner content while in OLED Blackout so GPU draws zero 120Hz frames!
                    RunnerOLEDBlackoutOverlay(engine: engine) {
                        isBlackoutActive = false
                    }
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
                        title: L10n.pick("Flushing Wave Originals…", ar: "جارٍ حذف الأصول المضغوطة…"),
                        subtitle: L10n.pick(
                            "Confirm deletion in Apple Photos to free temporary space immediately.",
                            ar: "أكّد الحذف في صور Apple لتحرير المساحة المؤقتة فوراً."
                        )
                    )
                    .transition(.opacity)
                    .zIndex(250)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: isBlackoutActive)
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
                        .accessibilityLabel(L10n.pick("Enable OLED Blackout Mode", ar: "تفعيل التعتيم التلقائي للشاشة"))
                    }
                } else if !engine.isRunning && !isBlackoutActive {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.t("Close")) {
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
                    .applyAppLanguage()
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

    // MARK: - Active Runner View (Isolated 120Hz Leaf Subviews + Rolling Counters + Last 50 Feed)

    private var activeRunnerBody: some View {
        let settingsSummary = libraryStore.compressionSettings.summaryTag(for: engine.mediaScope)

        return VStack(spacing: 14) {
            Spacer(minLength: 2)

            // Isolated live Pace + Thermal Telemetry + Rolling ETA header
            RunnerTelemetryHeaderView(engine: engine)

            // Isolated Thermal Cooling Banner (only observes thermalGuard.isCoolingDown)
            RunnerCoolingBannerView(engine: engine, isBlackoutActive: isBlackoutActive)

            // Isolated Progress Card: SweepBot leaf + Overall Counter leaf + 20Hz Item Progress leaf
            RunnerProgressCardView(
                engine: engine,
                settingsSummary: settingsSummary,
                isBlackoutActive: isBlackoutActive
            )

            // Isolated Aggregate Stats & Rolling Space Saved Odometer
            RunnerAggregateStatsCardView(engine: engine)

            // Isolated Capped Last-50 Recent Activity Feed (never re-diffed by 20Hz item progress ticks!)
            RunnerRecentActivityView(engine: engine) { asset in
                assetForXRay = asset
            }

            Spacer(minLength: 4)

            VStack(spacing: 10) {
                Text(
                    engine.backgroundManager.autoOLEDBlackoutEnabled
                        ? L10n.pick(
                            "Screen stays awake • Auto OLED Blackout after 30s idle • Tap moon anytime.",
                            ar: "تبقى الشاشة نشطة • تعتيم OLED تلقائي بعد 30 ثانية • اضغط القمر في أي وقت."
                        )
                        : (engine.backgroundManager.keepRunningInBackground
                            ? L10n.pick(
                                "Screen stays awake • Tap the moon icon for zero-glow OLED Blackout.",
                                ar: "تبقى الشاشة نشطة • اضغط أيقونة القمر لتعتيم OLED الكامل."
                            )
                            : L10n.pick(
                                "Screen stays awake while shrinking 1 asset at a time.",
                                ar: "تبقى الشاشة نشطة أثناء ضغط ملف واحد تلو الآخر."
                            ))
                )
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        engine.pauseByUser()
                    } label: {
                        Label(L10n.t("Pause"), systemImage: "pause.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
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
                        Text(L10n.pick("Stop & Keep", ar: "إيقاف وحفظ"))
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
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

                SweepBotView(mood: .paused, size: 126, isAnimationPaused: true)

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
                        Text(L10n.pick("Progress", ar: "التقدم"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text(L10n.ltr("\(L10n.num(engine.completedCount)) / \(L10n.num(engine.totalCount))"))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    if engine.totalSavedBytes > 0 {
                        HStack {
                            Text(L10n.pick("Net Saved So Far", ar: "المساحة المُوفَّرة حتى الآن"))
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
                                    : " (\(L10n.num(engine.flushableOriginalsCount)))"
                                Text(L10n.pick("Flush Originals Now\(sizeStr)", ar: "حذف الأصول المضغوطة الآن\(sizeStr)"))
                                    .font(.headline.weight(.bold).monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.78)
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
                        Label(
                            L10n.pick(
                                "Resume from #\(L10n.num(resumeNumber)) (\(L10n.num(engine.remainingCount)) left)",
                                ar: "استئناف من #\(L10n.num(resumeNumber)) (متبقي \(L10n.num(engine.remainingCount)))"
                            ),
                            systemImage: "play.fill"
                        )
                            .font(.headline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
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
                        Text(L10n.pick("Finish Here & Keep Progress", ar: "الإنهاء هنا وحفظ التقدم"))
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
                        Text(L10n.pick("Clear Unfinished Queue", ar: "مسح الدفعة غير المكتملة"))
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
            return L10n.pick("Batch Paused", ar: "تم إيقاف الدفعة مؤقتاً")
        case .pausedBySystem:
            return L10n.pick("Shrinking Paused by iOS", ar: "أوقف iOS الضغط مؤقتاً")
        case .pausedForOriginalsFlush:
            return L10n.pick("Checkpoint • Clear Originals", ar: "نقطة توقف • حذف الأصول")
        case .interruptedCrashRecovery:
            return L10n.pick("Resuming Interrupted Batch", ar: "استئناف دفعة متوقفة")
        }
    }

    private func pausedDescription(for reason: BatchPauseReason, resumeNumber: Int) -> String {
        switch reason {
        case .pausedByUser:
            return L10n.pick(
                "Your progress is safely saved. Resume from item #\(L10n.num(resumeNumber)) whenever you're ready.",
                ar: "تم حفظ تقدمك بأمان. استأنف من العنصر #\(L10n.num(resumeNumber)) متى شئت."
            )
        case .pausedBySystem:
            let processPhrase: String = {
                switch engine.category {
                case .videos: return L10n.pick("background video encoding", ar: "ضغط الفيديوهات في الخلفية")
                case .screenRecordings: return L10n.pick("background screen recording compression", ar: "ضغط تسجيلات الشاشة في الخلفية")
                case .screenshots: return L10n.pick("background screenshot compression", ar: "ضغط لقطات الشاشة في الخلفية")
                case .photosAndRAW: return L10n.pick("background photo compression", ar: "ضغط الصور في الخلفية")
                case .files: return L10n.pick("background media compression", ar: "ضغط الوسائط في الخلفية")
                }
            }()
            return L10n.pick(
                "iOS paused \(processPhrase) to manage device resources. Zero completed items were lost — tap below to continue cleanly.",
                ar: "أوقف iOS \(processPhrase) مؤقتاً لتنظيم موارد الجهاز. لم يُفقد أي عنصر مكتمل — اضغط أدناه للمتابعة بسلاسة."
            )
        case .pausedForOriginalsFlush:
            return L10n.pick(
                "Auto-pause limit reached so temporary storage stays lean. Flush completed originals to Recently Deleted, then continue!",
                ar: "تم بلوغ حد التوقف التلقائي للحفاظ على المساحة المؤقتة. احذف الأصول المكتملة إلى المحذوفة مؤخراً ثم تابع."
            )
        case .interruptedCrashRecovery:
            return L10n.pick(
                "All completed items were saved safely on disk. Tap below to pick up right at item #\(L10n.num(resumeNumber)).",
                ar: "تم حفظ جميع العناصر المكتملة بأمان. اضغط أدناه للمتابعة مباشرة من العنصر #\(L10n.num(resumeNumber))."
            )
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

    // MARK: - Wave Victory View with Per-Wave Micro-Flush Button

    private var waveVictoryView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    SweepBotView(mood: .celebrating, size: 170)

                    Text(L10n.pick("Batch Complete!", ar: "اكتملت الدفعة!"))
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    Text(L10n.pick(
                        "\(ByteSizeFormatter.formatHero(engine.totalSavedBytes)) Net Saved",
                        ar: "تم توفير \(ByteSizeFormatter.formatHero(engine.totalSavedBytes))"
                    ))
                        .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText(value: Double(engine.totalSavedBytes)))
                        .animation(.easeOut(duration: 0.25), value: engine.totalSavedBytes)

                    if engine.totalBeforeBytes > 0 && engine.totalAfterBytes > 0 {
                        Text(L10n.sizeArrow(before: engine.totalBeforeBytes, after: engine.totalAfterBytes))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.84))
                    }

                    HStack(spacing: 14) {
                        Label(L10n.pick("\(L10n.num(engine.shrunkCount)) shrunk", ar: "مضغوط: \(L10n.num(engine.shrunkCount))"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.88))
                        if engine.skippedCount > 0 {
                            Label(L10n.pick("\(L10n.num(engine.skippedCount)) skipped", ar: "متخطّى: \(L10n.num(engine.skippedCount))"), systemImage: "minus.circle")
                                .foregroundStyle(.white.opacity(0.58))
                        }
                        if engine.failedCount > 0 {
                            Label(L10n.pick("\(L10n.num(engine.failedCount)) failed", ar: "فشل: \(L10n.num(engine.failedCount))"), systemImage: "exclamationmark.triangle.fill")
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
                                : " (\(L10n.num(engine.flushableOriginalsCount)))"
                            Text(L10n.pick("Flush Originals Now\(sizeStr)", ar: "حذف الأصول المضغوطة الآن\(sizeStr)"))
                                .font(.headline.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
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
                    Text(L10n.t("Done"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                if !engine.recentRecords.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        let headerSuffix = engine.completedCount > 50 ? L10n.pick(" (LAST 50)", ar: " (آخر 50)") : ""
                        Text(L10n.pick(
                            "RECENT RESULTS\(headerSuffix) • TAP (i) FOR X-RAY",
                            ar: "النتائج الأخيرة\(headerSuffix) • اضغط (i) لفحص الملف"
                        ))
                            .font(.caption2.weight(.bold))
                            .tracking(L10n.isArabic ? 0 : 0.7)
                            .foregroundStyle(.white.opacity(0.45))

                        LazyVStack(spacing: 8) {
                            ForEach(engine.recentRecords.reversed()) { record in
                                RunnerRecordRowView(record: record) { asset in
                                    assetForXRay = asset
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }
}

// MARK: - Isolated 120Hz Runner Leaf Subviews (Zero Whole-Screen Re-Diffs!)

/// Top Pace / Thermal pill, rolling ETA, and live Steady <-> Fast toggle.
@MainActor
private struct RunnerTelemetryHeaderView: View {
    let engine: ChunkedBatchEngine
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        let pillAccent: Color = {
            if engine.thermalGuard.isCoolingDown || engine.thermalGuard.isHot { return OLEDTheme.amberAccent }
            if engine.thermalGuard.isWarm { return OLEDTheme.amberAccent }
            return engine.paceMode == .steady ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent
        }()

        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: engine.thermalGuard.isCoolingDown ? "thermometer.snowflake" : engine.paceMode.systemImage)
                    .font(.caption2.weight(.bold))
                Text(engine.liveStatusPillText)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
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
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.2), value: eta)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.elevatedSurface, in: Capsule())
            }

            Button {
                HapticsManager.shared.buttonTap()
                engine.setPaceMode(engine.paceMode == .steady ? .fast : .steady)
            } label: {
                Text(
                    engine.paceMode == .steady
                        ? L10n.pick("Go Fast", ar: "تسريع")
                        : L10n.pick("Go Steady", ar: "تهدئة")
                )
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.cyanAccent.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Thermal cooldown banner observing ONLY `thermalGuard.isCoolingDown`.
@MainActor
private struct RunnerCoolingBannerView: View {
    let engine: ChunkedBatchEngine
    let isBlackoutActive: Bool
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        Group {
            if engine.thermalGuard.isCoolingDown {
                VStack(spacing: 10) {
                    SweepBotView(mood: .coolingDown, size: 112, isAnimationPaused: isBlackoutActive)

                    HStack(spacing: 8) {
                        Image(systemName: "thermometer.snowflake")
                            .foregroundStyle(OLEDTheme.amberAccent)
                        Text(L10n.pick("Cooling iPhone to stay smooth…", ar: "جارٍ تبريد الآيفون للحفاظ على السلاسة…"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OLEDTheme.amberAccent.opacity(0.15), in: Capsule())

                    Text(L10n.pick(
                        "Checking temperature every 5s. Will automatically resume once cool.",
                        ar: "يتم فحص الحرارة كل 5 ثوانٍ، وسيتم الاستئناف تلقائياً فور انخفاضها."
                    ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.06, green: 0.09, blue: 0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.35), lineWidth: 1))
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: engine.thermalGuard.isCoolingDown)
    }
}

/// Main progress card splitting the static SweepBot avatar slot, overall batch progress,
/// and 20Hz per-item progress into independent SwiftUI observation scopes.
@MainActor
private struct RunnerProgressCardView: View {
    let engine: ChunkedBatchEngine
    let settingsSummary: String
    let isBlackoutActive: Bool

    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 12) {
                RunnerBotAvatarSlot(engine: engine, isBlackoutActive: isBlackoutActive)
                RunnerOverallHeaderMetricsView(engine: engine, settingsSummary: settingsSummary)
            }

            RunnerOverallProgressBarView(engine: engine)

            Divider().background(Color.white.opacity(0.08))

            RunnerCurrentItemProgressView(engine: engine)
        }
        .padding(15)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }
}

/// Strict leaf container around `SweepBotView` — observes ONLY `isCoolingDown`,
/// so advancing items (`#39 -> #40`) or 20Hz progress ticks NEVER invalidate or restart SweepBot!
@MainActor
private struct RunnerBotAvatarSlot: View {
    let engine: ChunkedBatchEngine
    let isBlackoutActive: Bool

    var body: some View {
        if !engine.thermalGuard.isCoolingDown {
            SweepBotView(mood: .miniActive, size: 52, isAnimationPaused: isBlackoutActive)
        }
    }
}

/// Rolling `Processing X of Y` header leaf (observes ONLY `completedCount` & `totalCount`, never 20Hz `currentItemProgress`).
@MainActor
private struct RunnerOverallHeaderMetricsView: View {
    let engine: ChunkedBatchEngine
    let settingsSummary: String
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        let total = max(engine.totalCount, 1)
        let displayIndex = min(engine.completedCount + 1, total)

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.pick(
                    "Processing \(L10n.num(displayIndex)) of \(L10n.num(total))",
                    ar: "معالجة \(L10n.num(displayIndex)) من \(L10n.num(total))"
                ))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(displayIndex)))
                    .animation(.snappy(duration: 0.22), value: displayIndex)

                Text(settingsSummary)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            RunnerOverallPercentBadge(engine: engine)
        }
    }
}

/// Isolated rolling overall percentage leaf.
@MainActor
private struct RunnerOverallPercentBadge: View {
    let engine: ChunkedBatchEngine

    var body: some View {
        let overallPercent = Int((min(max(engine.overallFraction, 0), 1) * 100.0).rounded())
        Text("\(overallPercent)%")
            .font(.subheadline.weight(.heavy).monospacedDigit())
            .foregroundStyle(OLEDTheme.emeraldAccent)
            .contentTransition(.numericText(value: Double(overallPercent)))
            .animation(.linear(duration: 0.08), value: overallPercent)
    }
}

/// Smooth overall `ProgressView` bar leaf.
@MainActor
private struct RunnerOverallProgressBarView: View {
    let engine: ChunkedBatchEngine

    var body: some View {
        let fraction = min(max(engine.overallFraction, 0), 1)
        ProgressView(value: fraction)
            .tint(OLEDTheme.emeraldAccent)
            .animation(.linear(duration: 0.08), value: fraction)
    }
}

/// Sole observer of 20Hz `engine.currentItemProgress`, phase label, and item metadata tag.
@MainActor
private struct RunnerCurrentItemProgressView: View {
    let engine: ChunkedBatchEngine

    var body: some View {
        let clamped = min(max(engine.currentItemProgress, 0), 1)
        let pct = Int((clamped * 100.0).rounded())

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(engine.currentPhaseLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Text("\(pct)%")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .contentTransition(.numericText(value: Double(pct)))
                    .animation(.linear(duration: 0.08), value: pct)
            }

            ProgressView(value: clamped)
                .tint(OLEDTheme.cyanAccent)
                .animation(.linear(duration: 0.08), value: clamped)

            if !engine.currentItemMetaTag.isEmpty {
                Text(engine.currentItemMetaTag)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}

/// Rolling aggregate stats card observing ONLY `totalSavedBytes`, `shrunkCount`, `skippedCount`, `failedCount`.
@MainActor
private struct RunnerAggregateStatsCardView: View {
    let engine: ChunkedBatchEngine
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        VStack(spacing: 8) {
            HStack {
                Label(L10n.t("Net Space Saved"), systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.84))
                Spacer()
                Text(ByteSizeFormatter.format(engine.totalSavedBytes))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                    .contentTransition(.numericText(value: Double(engine.totalSavedBytes)))
                    .animation(.easeOut(duration: 0.24), value: engine.totalSavedBytes)
            }

            HStack(spacing: 14) {
                Label(
                    L10n.pick("\(L10n.num(engine.shrunkCount)) shrunk", ar: "مضغوط: \(L10n.num(engine.shrunkCount))"),
                    systemImage: "checkmark.circle.fill"
                )
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                    .contentTransition(.numericText(value: Double(engine.shrunkCount)))
                    .animation(.snappy(duration: 0.20), value: engine.shrunkCount)

                if engine.skippedCount > 0 {
                    Label(
                        L10n.pick("\(L10n.num(engine.skippedCount)) skipped", ar: "متخطّى: \(L10n.num(engine.skippedCount))"),
                        systemImage: "minus.circle"
                    )
                        .foregroundStyle(.white.opacity(0.58))
                        .contentTransition(.numericText(value: Double(engine.skippedCount)))
                        .animation(.snappy(duration: 0.20), value: engine.skippedCount)
                }

                if engine.failedCount > 0 {
                    Label(
                        L10n.pick("\(L10n.num(engine.failedCount)) failed", ar: "فشل: \(L10n.num(engine.failedCount))"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                        .foregroundStyle(OLEDTheme.amberAccent)
                        .contentTransition(.numericText(value: Double(engine.failedCount)))
                        .animation(.snappy(duration: 0.20), value: engine.failedCount)
                }
                Spacer()
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
        }
        .padding(14)
        .background(Color(red: 0.075, green: 0.105, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.32), lineWidth: 1))
    }
}

/// Virtualized, capped-at-50 Recent Activity feed completely insulated from 20Hz item progress ticks.
@MainActor
private struct RunnerRecentActivityView: View {
    let engine: ChunkedBatchEngine
    let onSelectXRay: (PHAsset) -> Void
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        if !engine.recentRecords.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if engine.completedCount > 50 {
                    Text(L10n.pick(
                        "RECENT ACTIVITY (LAST 50 OF \(L10n.num(engine.completedCount)))",
                        ar: "النشاط الأخير (آخر 50 من \(L10n.num(engine.completedCount)))"
                    ))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .tracking(L10n.isArabic ? 0 : 0.6)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 2)
                }

                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(engine.recentRecords.reversed()) { record in
                            RunnerRecordRowView(record: record, onSelectXRay: onSelectXRay)
                        }
                    }
                }
                .frame(maxHeight: 195)
            }
        }
    }
}

/// Pure `#000000` OLED Blackout overlay observing minimal live counters without animating GPU frames.
@MainActor
private struct RunnerOLEDBlackoutOverlay: View {
    let engine: ChunkedBatchEngine
    let onWake: () -> Void
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        let displayIndex = min(engine.completedCount + 1, max(engine.totalCount, 1))
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                if engine.thermalGuard.isCoolingDown {
                    Text(L10n.pick("Cooling iPhone…", ar: "جارٍ تبريد الآيفون…"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OLEDTheme.amberAccent.opacity(0.55))
                }
                Text(L10n.pick(
                    "Shrinking \(L10n.num(displayIndex)) of \(L10n.num(max(engine.totalCount, 1))) • \(ByteSizeFormatter.format(engine.totalSavedBytes)) saved",
                    ar: "ضغط \(L10n.num(displayIndex)) من \(L10n.num(max(engine.totalCount, 1))) • تم توفير \(ByteSizeFormatter.format(engine.totalSavedBytes))"
                ))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .multilineTextAlignment(.center)

                let etaBit = engine.formattedETA.map { " • \($0)" } ?? ""
                Text(L10n.pick(
                    "\(engine.liveStatusPillText)\(etaBit) • Tap anywhere to wake",
                    ar: "\(engine.liveStatusPillText)\(etaBit) • المس الشاشة للإيقاظ"
                ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.24))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onWake)
    }
}

/// Stable-ID row for a single recent batch record.
@MainActor
private struct RunnerRecordRowView: View {
    let record: PersistedBatchRecord
    let onSelectXRay: (PHAsset) -> Void

    var body: some View {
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
                            ? L10n.ltr("\(record.resolutionTag) • \(ByteSizeFormatter.formatDuration(record.duration)) • \(Int(fps.rounded())) fps")
                            : L10n.ltr("\(record.resolutionTag) • HEIC")
                    )
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    Text(L10n.sizeArrow(before: orig, after: comp, savingsPercent: pct))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                Text(L10n.ltr("-\(ByteSizeFormatter.format(savedB))"))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)

            case .skipped(let reason):
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.white.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.resolutionTag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text(L10n.pick("Skipped • \(L10n.t(reason))", ar: "تم التخطي • \(L10n.t(reason))"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()

            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(OLEDTheme.amberAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("\(record.resolutionTag) • Failed", ar: "\(record.resolutionTag) • فشل"))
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
                    onSelectXRay(asset)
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
