import Photos
import SwiftUI
import UIKit

/// Active Wave / Batch Runner executing strictly 1 asset at a time with:
/// - **SweepBot v2** live moods (`.miniActive` while shrinking, `.coolingDown` during Thermal Guard, `.celebrating` on completion)
/// - **Thermal Cooldown Guard** automatic pause/resume when iPhone reaches `.serious`/`.critical`
/// - **Background Keep-Alive** (`.mixWithOthers` silent audio + iOS 26 `BGContinuedProcessingTask`)
/// - **Auto-Resuming Persisted Queue** (`Documents/batch_shrink_queue.json`) on VideoToolbox background interruptions
/// - **OLED Blackout Mode** (`moon.fill` pure `#000000` screen with dim 35% progress & thermal status)
/// - **Per-Wave Micro-Flush Flow:** Prominent **`Flush Wave Originals Now (X.XX GB)`** button on completion!
struct ActiveWaveRunnerView: View {
    let launch: ActiveWaveLaunch
    let libraryStore: PhotoLibraryStore
    let onFinishedAll: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var backgroundManager = BatchBackgroundManager()
    @State private var queuePersistence = BatchQueuePersistenceStore()
    @State private var thermalGuard = ThermalGuard()

    @State private var activeQueueState: PersistedBatchQueueState?
    @State private var isRunning = false
    @State private var isPausedByIOS = false
    @State private var isCompleted = false
    @State private var isBlackoutActive = false

    @State private var currentItemProgress: Double = 0
    @State private var currentPhaseLabel: String = "Preparing…"
    @State private var currentItemMetaTag: String = ""
    @State private var processedRecords: [PersistedBatchRecord] = []
    @State private var totalSavedBytes: Int64 = 0
    @State private var totalBeforeBytes: Int64 = 0
    @State private var totalAfterBytes: Int64 = 0
    @State private var waveOriginalAssetIDs: [String] = []
    @State private var queueTotalCount: Int = 1

    @State private var queueTask: Task<Void, Never>?
    @State private var activeHandle = CompressionCancellationHandle()
    @State private var hasFlushedWaveOriginals = false
    @State private var flushStatusMessage: String?
    @State private var assetForXRay: PHAsset?

    private var completedCount: Int { processedRecords.count }

    private var launchMediaScope: CompressionMediaScope {
        switch launch.category {
        case .screenRecordings: return .screenRecordingsOnly
        case .videos: return .videosOnly
        case .photosAndRAW, .screenshots: return .photosOnly
        case .files: return .mixed
        }
    }

    private var remainingCount: Int {
        activeQueueState?.pendingAssetIDs.count ?? max(0, queueTotalCount - completedCount)
    }

    private var shrunkSuccessCount: Int {
        processedRecords.filter {
            if case .saved = $0.outcome { return true }
            return false
        }.count
    }

    private var skippedCount: Int {
        processedRecords.filter {
            if case .skipped = $0.outcome { return true }
            return false
        }.count
    }

    private var flushableOriginalsBytes: Int64 {
        let meta = libraryStore.allMetadataSnapshot()
        return waveOriginalAssetIDs.reduce(0) { $0 + (meta[$1]?.fileSizeBytes ?? 0) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isCompleted {
                    waveVictoryView
                } else if isPausedByIOS {
                    pausedByIOSView
                } else {
                    activeRunnerBody
                }

                if isBlackoutActive {
                    oledBlackoutOverlay
                        .transition(.opacity)
                        .zIndex(200)
                }

                if libraryStore.isPerformingDeletion {
                    SweepBotActiveOverlay(
                        title: "Flushing Wave Originals…",
                        subtitle: "Confirm deletion in Apple Photos to free temporary space immediately."
                    )
                    .transition(.opacity)
                    .zIndex(250)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isBlackoutActive)
            .animation(.easeInOut(duration: 0.2), value: thermalGuard.isCoolingDown)
            .navigationTitle(launch.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar(isBlackoutActive ? .hidden : .visible, for: .navigationBar)
            .statusBarHidden(isBlackoutActive)
            .persistentSystemOverlays(isBlackoutActive ? .hidden : .automatic)
            .toolbar {
                if isRunning && !isBlackoutActive {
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
                } else if !isRunning && !isBlackoutActive {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") {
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
        .interactiveDismissDisabled(isRunning)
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
            if !isRunning && !isCompleted && !isPausedByIOS {
                startInitialExecution()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active && isPausedByIOS {
                autoResumePausedWave()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if isPausedByIOS {
                autoResumePausedWave()
            }
        }
        .onDisappear {
            isBlackoutActive = false
            if isRunning {
                stopKeepingPersistence()
            } else {
                UIApplication.shared.isIdleTimerDisabled = false
                backgroundManager.stopBatchSession(succeeded: false)
            }
        }
    }

    // MARK: - Active Runner View (With SweepBot v2 + Thermal Cooldown Pill)

    private var activeRunnerBody: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))

        return VStack(spacing: 16) {
            Spacer(minLength: 4)

            if thermalGuard.isCoolingDown {
                // Thermal Cooldown Banner with SweepBot's icy cooling state
                VStack(spacing: 10) {
                    SweepBotView(mood: .coolingDown, size: 120)

                    HStack(spacing: 8) {
                        Image(systemName: "thermometer.snowflake")
                            .foregroundStyle(OLEDTheme.amberAccent)
                        Text("Cooling iPhone to stay smooth… (\(thermalGuard.cooldownSecondsRemaining)s)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.amberAccent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OLEDTheme.amberAccent.opacity(0.15), in: Capsule())

                    Text("Wave will automatically resume once thermal state returns to nominal.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.06, green: 0.09, blue: 0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.35), lineWidth: 1))
            }

            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    if !thermalGuard.isCoolingDown {
                        SweepBotView(mood: .miniActive, size: 54)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Processing \(displayIndex.formatted()) of \(queueTotalCount.formatted())")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                        Text(libraryStore.compressionSettings.summaryTag(for: launchMediaScope))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }

                    Spacer()

                    Text(thermalGuard.statusLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(thermalGuard.isHot ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (thermalGuard.isHot ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent).opacity(0.14),
                            in: Capsule()
                        )
                }

                ProgressView(
                    value: queueTotalCount > 0
                        ? min(1.0, (Double(completedCount) + currentItemProgress) / Double(queueTotalCount))
                        : 0
                )
                .tint(OLEDTheme.emeraldAccent)

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(currentPhaseLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Spacer()
                        Text("\(Int(min(max(currentItemProgress, 0), 1) * 100))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }

                    ProgressView(value: min(max(currentItemProgress, 0), 1))
                        .tint(OLEDTheme.cyanAccent)

                    if !currentItemMetaTag.isEmpty {
                        Text(currentItemMetaTag)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            .padding(16)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

            // Rolling Space Saved Counter
            HStack {
                Label("Wave Net Space Saved", systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.84))
                Spacer()
                Text(ByteSizeFormatter.format(totalSavedBytes))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                    .contentTransition(.numericText())
            }
            .padding(15)
            .background(Color(red: 0.075, green: 0.105, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.32), lineWidth: 1))

            if !processedRecords.isEmpty {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(processedRecords.reversed()) { record in
                            recordRow(record)
                        }
                    }
                }
                .frame(maxHeight: 210)
            }

            Spacer()

            VStack(spacing: 10) {
                Text(
                    backgroundManager.keepRunningInBackground
                        ? "Background keep-alive active • Tap the moon icon for zero-glow OLED Blackout Mode."
                        : "Screen stays awake while shrinking 1 asset at a time."
                )
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

                Button(role: .destructive) {
                    cancelAndClearWave()
                } label: {
                    Text("Cancel Wave")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(OLEDTheme.coralAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(OLEDTheme.coralAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
    }

    // MARK: - Paused By iOS Interruption Recovery View

    private var pausedByIOSView: some View {
        VStack(spacing: 20) {
            Spacer()

            SweepBotView(mood: .idle, size: 140)

            VStack(spacing: 8) {
                Text("Wave Paused by iOS")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text("iOS temporarily paused background encoding while another app was active. Tap below to resume the remaining \(remainingCount.formatted()) items cleanly.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button {
                    HapticsManager.shared.buttonTap()
                    autoResumePausedWave()
                } label: {
                    Label("Resume Wave (\(remainingCount.formatted()) left)", systemImage: "play.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(OLEDTheme.cyanAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    cancelAndClearWave()
                } label: {
                    Text("Cancel & Clear Queue")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OLEDTheme.coralAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(22)
    }

    // MARK: - OLED Blackout Overlay (Includes Thermal Status)

    private var oledBlackoutOverlay: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))
        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                if thermalGuard.isCoolingDown {
                    Text("Cooling iPhone… (\(thermalGuard.cooldownSecondsRemaining)s)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent.opacity(0.55))
                }
                Text("Compressing \(displayIndex.formatted()) of \(queueTotalCount.formatted()) • \(ByteSizeFormatter.format(totalSavedBytes)) saved")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .multilineTextAlignment(.center)

                Text("Thermal: \(thermalGuard.statusLabel) • Tap anywhere to wake")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.25))
            }
            .padding(.horizontal, 28)
        }
        .contentShape(Rectangle())
        .onTapGesture { isBlackoutActive = false }
    }

    // MARK: - Wave Victory View with Per-Wave Micro-Flush Button!

    private var waveVictoryView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    SweepBotView(mood: .celebrating, size: 176)

                    Text("Wave Complete!")
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    Text("\(ByteSizeFormatter.formatHero(totalSavedBytes)) Net Saved")
                        .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText())

                    if totalBeforeBytes > 0 && totalAfterBytes > 0 {
                        Text("\(ByteSizeFormatter.format(totalBeforeBytes)) → \(ByteSizeFormatter.format(totalAfterBytes))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.84))
                    }

                    HStack(spacing: 14) {
                        Label("\(shrunkSuccessCount.formatted()) shrunk", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.88))
                        if skippedCount > 0 {
                            Label("\(skippedCount.formatted()) skipped", systemImage: "minus.circle")
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 16)
                .background(Color(red: 0.075, green: 0.10, blue: 0.105), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.42), lineWidth: 1))

                // PER-WAVE MICRO-FLUSH BUTTON (Prevents temporary storage bloat across waves!)
                if !waveOriginalAssetIDs.isEmpty && !hasFlushedWaveOriginals {
                    Button {
                        flushWaveOriginalsNow()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash.fill")
                            let sizeStr = flushableOriginalsBytes > 0
                                ? " (\(ByteSizeFormatter.format(flushableOriginalsBytes)))"
                                : " (\(waveOriginalAssetIDs.count))"
                            Text("Flush Wave Originals Now\(sizeStr)")
                                .font(.headline.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else if let flushStatusMessage {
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
                    onFinishedAll()
                    dismiss()
                } label: {
                    Text("Back to Mission")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                if !processedRecords.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("WAVE RESULTS (TAP (i) FOR X-RAY)")
                            .font(.caption2.weight(.bold))
                            .tracking(0.7)
                            .foregroundStyle(.white.opacity(0.45))

                        ForEach(processedRecords) { record in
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

    // MARK: - Execution Pipeline

    private func startInitialExecution() {
        if let resumed = launch.resumedQueueState {
            runWave(from: resumed)
        } else {
            let settings = libraryStore.compressionSettings
            let initial = PersistedBatchQueueState(
                orderedAssetIDs: launch.assetIDs,
                pendingAssetIDs: launch.assetIDs,
                preset: settings.videoPreset,
                photoPreset: settings.photoPreset,
                includeLivePhotos: settings.includeLivePhotos,
                targetAlbumID: launch.targetAlbumID,
                scopeTitle: launch.title,
                completedRecords: [],
                totalSavedBytes: 0,
                planID: launch.planID,
                chunkID: launch.chunkID,
                category: launch.category,
                waveOriginalAssetIDs: [],
                totalBeforeBytes: 0,
                totalAfterBytes: 0,
                settings: settings
            )
            runWave(from: initial)
        }
    }

    private func autoResumePausedWave() {
        guard isPausedByIOS, let state = activeQueueState, !state.pendingAssetIDs.isEmpty else { return }
        runWave(from: state)
    }

    private func runWave(from initialState: PersistedBatchQueueState) {
        queueTask?.cancel()
        activeHandle.cancel()

        activeQueueState = initialState
        processedRecords = initialState.completedRecords
        totalSavedBytes = initialState.totalSavedBytes
        totalBeforeBytes = initialState.totalBeforeBytes
        totalAfterBytes = initialState.totalAfterBytes
        waveOriginalAssetIDs = initialState.waveOriginalAssetIDs
        queueTotalCount = max(
            initialState.orderedAssetIDs.count,
            initialState.completedRecords.count + initialState.pendingAssetIDs.count
        )

        isPausedByIOS = false
        isCompleted = false
        isRunning = true
        currentItemProgress = 0
        currentPhaseLabel = "Preparing wave…"

        UIApplication.shared.isIdleTimerDisabled = true
        backgroundManager.startBatchSession(
            totalCount: queueTotalCount,
            completedCount: processedRecords.count,
            savedBytes: totalSavedBytes
        )

        queueTask = Task { @MainActor in
            var state = initialState
            await queuePersistence.save(state)

            var pausedByInterruption = false
            var cancelledByUser = false

            while let nextID = state.pendingAssetIDs.first {
                if Task.isCancelled {
                    cancelledByUser = true
                    break
                }

                // Smart Thermal Cooldown Guard check cleanly between items
                await thermalGuard.waitForSafeTemperatureIfNeeded(
                    guardEnabled: state.settings.thermalCooldownGuard
                )
                if Task.isCancelled {
                    cancelledByUser = true
                    break
                }

                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [nextID], options: nil).firstObject else {
                    state.pendingAssetIDs.removeFirst()
                    activeQueueState = state
                    await queuePersistence.save(state)
                    continue
                }

                let cachedMeta = libraryStore.cachedMetadata(for: nextID)
                let knownBytes = cachedMeta?.fileSizeBytes ?? LibraryIndexEngine.computeAssetByteSize(asset)
                let isScreenRec = libraryStore.isScreenRecording(asset)
                let resTag = cachedMeta?.resolutionTag ?? (asset.mediaType == .video ? "Video" : "Photo")
                let itemCategory: StorageCategory = {
                    if isScreenRec { return .screenRecordings }
                    if asset.mediaType == .video { return .videos }
                    if asset.mediaSubtypes.contains(.photoScreenshot) { return .screenshots }
                    return .photosAndRAW
                }()

                currentItemProgress = 0
                currentItemMetaTag = "\(resTag) • \(knownBytes > 0 ? ByteSizeFormatter.format(knownBytes) : "iCloud")"
                currentPhaseLabel = asset.mediaType == .video ? "Loading video…" : "Loading photo…"

                let handle = CompressionCancellationHandle()
                activeHandle = handle
                let startedInBackground = (UIApplication.shared.applicationState != .active)

                do {
                    let record: PersistedBatchRecord

                    if asset.mediaType == .video {
                        let result = try await VideoCompressorService.compressWithSettings(
                            phAsset: asset,
                            settings: state.settings,
                            isKnownScreenRecording: isScreenRec,
                            targetAlbumID: state.targetAlbumID,
                            knownOriginalBytes: knownBytes,
                            cancellation: handle
                        ) { progress in
                            Task { @MainActor in
                                switch progress {
                                case .downloadingFromCloud(let p):
                                    currentPhaseLabel = "Downloading video from iCloud…"
                                    currentItemProgress = p * 0.4
                                case .transcoding(let p):
                                    currentPhaseLabel = isScreenRec ? "Shrinking Screen Recording (HEVC)…" : "Shrinking Video (HEVC)…"
                                    currentItemProgress = 0.4 + p * 0.56
                                case .savingToLibrary:
                                    currentPhaseLabel = "Saving copy & preserving albums…"
                                    currentItemProgress = 0.98
                                }
                            }
                        }

                        switch result {
                        case .saved(let orig, let comp, let fps, _, _, let createdID):
                            let saved = max(0, orig - comp)
                            state.totalSavedBytes += saved
                            state.totalBeforeBytes += orig
                            state.totalAfterBytes += comp
                            state.waveOriginalAssetIDs.append(nextID)
                            withAnimation(.easeOut(duration: 0.2)) {
                                totalSavedBytes = state.totalSavedBytes
                                totalBeforeBytes = state.totalBeforeBytes
                                totalAfterBytes = state.totalAfterBytes
                                waveOriginalAssetIDs = state.waveOriginalAssetIDs
                            }
                            libraryStore.recordCompressionSaved(
                                originalAssetID: nextID,
                                createdAssetID: createdID,
                                category: itemCategory,
                                originalBytes: orig,
                                compressedBytes: comp,
                                recordLedgerNow: false
                            )
                            libraryStore.queueAssetsForTrash([nextID])
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: resTag,
                                duration: asset.duration,
                                mediaKind: .video,
                                outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: fps)
                            )

                        case .skipped(let reason, _, _):
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: resTag,
                                duration: asset.duration,
                                mediaKind: .video,
                                outcome: .skipped(reason: reason)
                            )
                        }
                    } else {
                        let result = try await PhotoCompressorService.compressAndSave(
                            phAsset: asset,
                            settings: state.settings,
                            targetAlbumID: state.targetAlbumID,
                            knownOriginalBytes: knownBytes,
                            cancellation: handle
                        ) { progress in
                            Task { @MainActor in
                                switch progress {
                                case .downloadingFromCloud(let p):
                                    currentPhaseLabel = "Downloading photo from iCloud…"
                                    currentItemProgress = p * 0.5
                                case .encoding:
                                    currentPhaseLabel = "Encoding Display-P3 HEIC…"
                                    currentItemProgress = 0.74
                                case .savingToLibrary:
                                    currentPhaseLabel = "Saving HEIC & organizing albums…"
                                    currentItemProgress = 0.96
                                }
                            }
                        }

                        switch result {
                        case .saved(let orig, let comp, _, _, let createdID):
                            let saved = max(0, orig - comp)
                            state.totalSavedBytes += saved
                            state.totalBeforeBytes += orig
                            state.totalAfterBytes += comp
                            state.waveOriginalAssetIDs.append(nextID)
                            withAnimation(.easeOut(duration: 0.2)) {
                                totalSavedBytes = state.totalSavedBytes
                                totalBeforeBytes = state.totalBeforeBytes
                                totalAfterBytes = state.totalAfterBytes
                                waveOriginalAssetIDs = state.waveOriginalAssetIDs
                            }
                            libraryStore.recordCompressionSaved(
                                originalAssetID: nextID,
                                createdAssetID: createdID,
                                category: itemCategory,
                                originalBytes: orig,
                                compressedBytes: comp,
                                recordLedgerNow: false
                            )
                            libraryStore.queueAssetsForTrash([nextID])
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: resTag,
                                duration: 0,
                                mediaKind: .photo,
                                outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: 0)
                            )

                        case .skipped(let reason, _, _):
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: resTag,
                                duration: 0,
                                mediaKind: .photo,
                                outcome: .skipped(reason: reason)
                            )
                        }
                    }

                    state.pendingAssetIDs.removeFirst()
                    state.completedRecords.append(record)
                    processedRecords = state.completedRecords
                    activeQueueState = state

                    await queuePersistence.save(state)
                    backgroundManager.updateProgress(
                        completedCount: state.completedRecords.count,
                        totalCount: queueTotalCount,
                        savedBytes: state.totalSavedBytes
                    )

                    if let pid = state.planID, let cid = state.chunkID, !state.pendingAssetIDs.isEmpty {
                        await libraryStore.wavePlanStore.updateChunkStatus(
                            planID: pid,
                            chunkID: cid,
                            status: .paused(completedCount: state.completedRecords.count)
                        )
                    }
                } catch is CancellationError {
                    cancelledByUser = true
                    break
                } catch {
                    let appNotActive = startedInBackground || (UIApplication.shared.applicationState != .active)
                    if BatchQueuePersistenceStore.isRecoverableBackgroundInterruption(
                        error,
                        appWasBackgrounded: appNotActive
                    ) {
                        pausedByInterruption = true
                        activeQueueState = state
                        await queuePersistence.save(state)
                        backgroundManager.notifyBatchPausedByIOS(remainingCount: state.pendingAssetIDs.count)
                        break
                    }

                    let failRec = PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: resTag,
                        duration: asset.mediaType == .video ? asset.duration : 0,
                        mediaKind: asset.mediaType == .video ? .video : .photo,
                        outcome: .failed(message: error.localizedDescription)
                    )
                    state.pendingAssetIDs.removeFirst()
                    state.completedRecords.append(failRec)
                    processedRecords = state.completedRecords
                    activeQueueState = state
                    await queuePersistence.save(state)
                }
            }

            UIApplication.shared.isIdleTimerDisabled = false
            isBlackoutActive = false
            isRunning = false

            if pausedByInterruption {
                isPausedByIOS = true
                backgroundManager.stopBatchSession(succeeded: false)
                await libraryStore.refreshUnfinishedBatchQueue()
            } else if cancelledByUser {
                backgroundManager.stopBatchSession(succeeded: false)
                await libraryStore.refreshUnfinishedBatchQueue()
            } else {
                await queuePersistence.clear()
                activeQueueState = nil
                isCompleted = true
                backgroundManager.stopBatchSession(succeeded: true)
                await libraryStore.refreshUnfinishedBatchQueue()

                let shrunk = state.completedRecords.filter {
                    if case .saved = $0.outcome { return true }
                    return false
                }.count
                let skipped = state.completedRecords.filter {
                    if case .skipped = $0.outcome { return true }
                    return false
                }.count

                if let pid = state.planID, let cid = state.chunkID {
                    await libraryStore.wavePlanStore.updateChunkStatus(
                        planID: pid,
                        chunkID: cid,
                        status: .completed(shrunkCount: shrunk, skippedCount: skipped, savedBytes: state.totalSavedBytes)
                    )
                }

                if shrunk > 0 && state.totalSavedBytes > 0 {
                    libraryStore.recordBatchWaveLedgerEntry(
                        title: state.scopeTitle ?? "Wave Shrink",
                        category: state.category,
                        itemCount: shrunk,
                        beforeBytes: state.totalBeforeBytes,
                        afterBytes: state.totalAfterBytes
                    )
                    HapticsManager.shared.celebrationSequence()
                }

                backgroundManager.notifyWaveCompletedIfBackgrounded(
                    waveTitle: state.scopeTitle ?? "Wave",
                    shrunkCount: shrunk,
                    savedBytes: state.totalSavedBytes
                )
            }
        }
    }

    private func flushWaveOriginalsNow() {
        guard !waveOriginalAssetIDs.isEmpty, !hasFlushedWaveOriginals else { return }
        HapticsManager.shared.buttonTap()
        let idsToDelete = waveOriginalAssetIDs
        Task {
            let outcome = await libraryStore.deleteSpecificAssets(
                idsToDelete,
                ledgerTitle: "Wave Originals Flush"
            )
            switch outcome {
            case .deleted(let count, let diskBytes, _, _):
                hasFlushedWaveOriginals = true
                let sizeStr = diskBytes > 0 ? " (\(ByteSizeFormatter.format(diskBytes)))" : ""
                flushStatusMessage = "Flushed \(count) wave originals\(sizeStr) to Recently Deleted! Net savings counted once."
                HapticsManager.shared.celebrationSequence()
            case .nothingToDelete:
                hasFlushedWaveOriginals = true
                flushStatusMessage = "Wave originals already cleared."
            case .cancelled:
                break
            case .failed(let err):
                flushStatusMessage = "Could not flush originals: \(err)"
            }
        }
    }

    private func stopKeepingPersistence() {
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunning = false
        backgroundManager.stopBatchSession(succeeded: false)
    }

    private func cancelAndClearWave() {
        HapticsManager.shared.buttonTap()
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunning = false
        isPausedByIOS = false
        activeQueueState = nil
        backgroundManager.stopBatchSession(succeeded: false)

        Task {
            await queuePersistence.clear()
            await libraryStore.refreshUnfinishedBatchQueue()
        }
        if !processedRecords.isEmpty {
            isCompleted = true
        } else {
            onFinishedAll()
            dismiss()
        }
    }
}
