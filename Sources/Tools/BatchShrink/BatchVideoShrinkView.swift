import Photos
import SwiftUI
import UIKit

private struct SendableVideoFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Lightweight row model for the Batch 60fps Video Shrink list (stores asset ID + stats, never retains pixel buffers).
private struct BatchVideoRowItem: Identifiable, Hashable, Sendable {
    let id: String
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let creationDate: Date?

    var shortEdge: Int { min(pixelWidth, pixelHeight) }
    var longEdge: Int { max(pixelWidth, pixelHeight) }

    var is4K: Bool {
        shortEdge >= 2000 || longEdge >= 3800
    }

    var resolutionTag: String {
        if is4K { return "4K" }
        if shortEdge >= 1400 { return "2K" }
        if shortEdge >= 1000 { return "1080p" }
        if shortEdge >= 700 { return "720p" }
        return "\(shortEdge)p"
    }

    static func fromAsset(_ asset: PHAsset, cachedBytes: Int64?) -> BatchVideoRowItem {
        let bytes = (cachedBytes ?? 0) > 0 ? (cachedBytes ?? 0) : FileSizeCacheStore.computeAssetByteSize(asset)
        return BatchVideoRowItem(
            id: asset.localIdentifier,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.duration,
            fileSizeBytes: bytes,
            creationDate: asset.creationDate
        )
    }
}

/// Dedicated Batch 60fps Video Shrink tool using Smart Cap presets (never upscales, preserves native FPS,
/// smart relative HEVC bitrates + quality floors, dual-layer background keep-alive, persisted resumable
/// queue across interruptions/restarts, local completion notifications, and minimal OLED Blackout mode).
struct BatchVideoShrinkView: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.scenePhase) private var scenePhase

    @State private var backgroundManager = BatchBackgroundManager()
    @State private var queuePersistence = BatchQueuePersistenceStore()

    @State private var items: [BatchVideoRowItem] = []
    @State private var selectedIDs: Set<String> = []
    @State private var selectedPreset: SmartCapPreset = .cap1080p

    // Progressive scan state
    @State private var isScanningVideos = true
    @State private var scanCompleted = 0
    @State private var scanTotal = 0
    @State private var scanTask: Task<Void, Never>?

    // Persisted & active queue execution state
    @State private var activeQueueState: PersistedBatchQueueState?
    @State private var unfinishedSavedQueue: PersistedBatchQueueState?
    @State private var isRunningQueue = false
    @State private var isPausedByIOS = false
    @State private var isQueueFinished = false

    @State private var currentItemProgress: Double = 0
    @State private var currentPhaseLabel: String = ""
    @State private var currentActiveItem: BatchVideoRowItem?
    @State private var processedRecords: [PersistedBatchRecord] = []
    @State private var totalSavedBytes: Int64 = 0
    @State private var queueTotalCount = 0

    @State private var queueTask: Task<Void, Never>?
    @State private var activeHandle = CompressionCancellationHandle()
    @State private var isBlackoutActive = false
    @State private var showTrashSheet = false

    private var selectedItemsOrdered: [BatchVideoRowItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedItemsOrdered.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var completedCount: Int {
        processedRecords.count
    }

    private var remainingCount: Int {
        activeQueueState?.pendingAssetIDs.count ?? max(0, queueTotalCount - completedCount)
    }

    private var compressedSuccessCount: Int {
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

    private var keepRunningBinding: Binding<Bool> {
        Binding(
            get: { backgroundManager.keepRunningInBackground },
            set: { newValue in
                HapticsManager.shared.buttonTap()
                backgroundManager.keepRunningInBackground = newValue
            }
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isRunningQueue {
                queueRunnerView
            } else if isPausedByIOS {
                pausedByIOSView
            } else if isQueueFinished {
                queueSummaryView
            } else {
                selectionListView
            }

            if isBlackoutActive {
                oledBlackoutOverlay
                    .transition(.opacity)
                    .zIndex(200)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isBlackoutActive)
        .navigationTitle("Batch 60fps Shrink")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar(isBlackoutActive ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isBlackoutActive)
        .persistentSystemOverlays(isBlackoutActive ? .hidden : .automatic)
        .toolbar {
            if isRunningQueue && !isBlackoutActive {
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
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .task {
            if let saved = await queuePersistence.load(), !isRunningQueue && !isPausedByIOS {
                unfinishedSavedQueue = saved
            }
            if items.isEmpty {
                startVideoSizeScan()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active && isPausedByIOS {
                autoResumePausedBatch()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if isPausedByIOS {
                autoResumePausedBatch()
            }
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
            isBlackoutActive = false
            // If user navigated away while running, cancel active encode safely & release background layers.
            if isRunningQueue {
                stopActiveQueueKeepingPersistence()
            } else {
                UIApplication.shared.isIdleTimerDisabled = false
                backgroundManager.stopBatchSession(succeeded: false)
            }
        }
    }

    // MARK: - Phase 1: Largest-First Multi-Select Picker

    private var selectionListView: some View {
        VStack(spacing: 0) {
            if isScanningVideos {
                VStack(spacing: 8) {
                    HStack {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini).tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                            Text("Sorting videos by size…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        Text("\(scanCompleted.formatted()) / \(scanTotal.formatted())")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    ProgressView(value: scanTotal > 0 ? Double(scanCompleted) / Double(scanTotal) : 0)
                        .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.08, blue: 0.10))
            }

            if items.isEmpty && !isScanningVideos && unfinishedSavedQueue == nil {
                ContentUnavailableView(
                    "No Videos Found",
                    systemImage: "video.slash",
                    description: Text("Your Photo Library does not contain any videos to compress.")
                )
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let unfinished = unfinishedSavedQueue {
                            resumeUnfinishedBanner(unfinished)
                        }

                        smartCapSelectorCard
                        backgroundModeToggleCard
                        quickSelectBar

                        LazyVStack(spacing: 8) {
                            ForEach(items) { item in
                                BatchVideoSelectRow(
                                    item: item,
                                    isSelected: selectedIDs.contains(item.id),
                                    libraryStore: libraryStore
                                ) {
                                    HapticsManager.shared.buttonTap()
                                    if selectedIDs.contains(item.id) {
                                        selectedIDs.remove(item.id)
                                    } else {
                                        selectedIDs.insert(item.id)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 16)
                }
                .safeAreaInset(edge: .bottom) {
                    startQueueFooter
                }
            }
        }
    }

    private func resumeUnfinishedBanner(_ saved: PersistedBatchQueueState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title2)
                .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))

            VStack(alignment: .leading, spacing: 2) {
                Text("Resume Unfinished Batch (\(saved.pendingAssetIDs.count) left)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Text("\(saved.preset.shortTitle) • \(ByteSizeFormatter.format(saved.totalSavedBytes)) saved so far")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
            }

            Spacer(minLength: 4)

            Button("Resume") {
                HapticsManager.shared.buttonTap()
                unfinishedSavedQueue = nil
                resumeQueue(from: saved)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(red: 0.34, green: 0.86, blue: 1.0), in: Capsule())
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.buttonTap()
                unfinishedSavedQueue = nil
                Task { await queuePersistence.clear() }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(6)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss unfinished batch")
        }
        .padding(13)
        .background(Color(red: 0.08, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.42), lineWidth: 1)
        )
    }

    private var smartCapSelectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SMART CAP PRESET (STRICT NO-UPSCALE)")
                .font(.caption2.weight(.bold))
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.5))

            ForEach(SmartCapPreset.allCases) { preset in
                let isSelected = selectedPreset == preset
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedPreset = preset
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(
                                isSelected ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white.opacity(0.32)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(preset.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.60))
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.14)
                                    : Color(red: 0.085, green: 0.085, blue: 0.098)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.65)
                                    : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var backgroundModeToggleCard: some View {
        Toggle(isOn: keepRunningBinding) {
            HStack(spacing: 11) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep Running in Background")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Continues while locked or switching apps without pausing your music.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .tint(Color(red: 0.22, green: 0.78, blue: 0.96))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var quickSelectBar: some View {
        HStack(spacing: 8) {
            quickChip(title: "Select All 4K") {
                HapticsManager.shared.buttonTap()
                let fourK = items.filter(\.is4K).map(\.id)
                selectedIDs.formUnion(fourK)
            }

            quickChip(title: "Top 10 Largest") {
                HapticsManager.shared.buttonTap()
                selectedIDs = Set(items.prefix(10).map(\.id))
            }

            Spacer(minLength: 4)

            if !selectedIDs.isEmpty {
                Button("Clear") {
                    HapticsManager.shared.buttonTap()
                    selectedIDs.removeAll()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.46))
                .buttonStyle(.plain)
            }
        }
    }

    private func quickChip(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private var startQueueFooter: some View {
        VStack(spacing: 8) {
            Button {
                startFreshBatchQueue()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.bold))
                    Text(startButtonTitle)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    selectedIDs.isEmpty
                        ? Color.white.opacity(0.28)
                        : Color(red: 0.34, green: 0.86, blue: 1.0),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty)

            Text("Preserves exact native FPS • Originals are queued safely into Trash Queue, never silently deleted.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75)
        }
    }

    private var startButtonTitle: String {
        let count = selectedIDs.count
        guard count > 0 else { return "Select Videos to Shrink" }
        let noun = count == 1 ? "Video" : "Videos"
        if selectedTotalBytes > 0 {
            return "Shrink \(count) \(noun) (\(ByteSizeFormatter.format(selectedTotalBytes)))"
        }
        return "Shrink \(count) \(noun)"
    }

    // MARK: - Phase 2: Sequential Queue Runner

    private var queueRunnerView: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))

        return VStack(spacing: 20) {
            Spacer(minLength: 8)

            VStack(spacing: 14) {
                HStack {
                    Text("Processing \(displayIndex) of \(queueTotalCount)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                    Spacer()
                    Text(selectedPreset.shortTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.18), in: Capsule())
                }

                ProgressView(
                    value: queueTotalCount > 0
                        ? min(1.0, (Double(completedCount) + currentItemProgress) / Double(queueTotalCount))
                        : 0
                )
                .tint(Color(red: 0.20, green: 0.86, blue: 0.48))

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(currentPhaseLabel.isEmpty ? "Transcoding HEVC…" : currentPhaseLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Text("\(Int(min(max(currentItemProgress, 0), 1) * 100))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                    }

                    ProgressView(value: min(max(currentItemProgress, 0), 1))
                        .tint(Color(red: 0.34, green: 0.86, blue: 1.0))

                    if let active = currentActiveItem {
                        Text("\(active.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(active.duration)) • \(active.fileSizeBytes > 0 ? ByteSizeFormatter.format(active.fileSizeBytes) : "iCloud")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
            }
            .padding(18)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            )

            // Live Total Space Saved readout
            HStack {
                Label("Total Space Saved So Far", systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(ByteSizeFormatter.format(totalSavedBytes))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
            }
            .padding(16)
            .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.32), lineWidth: 1)
            )

            if !processedRecords.isEmpty {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(processedRecords.reversed()) { record in
                            processedRecordRow(record)
                        }
                    }
                }
                .frame(maxHeight: 210)
            }

            Spacer()

            VStack(spacing: 10) {
                Text(
                    backgroundManager.keepRunningInBackground
                        ? "Background keep-alive active • Tap the moon icon for zero-glow OLED mode."
                        : "Screen stays awake while shrinking 1 video at a time."
                )
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

                Button(role: .destructive) {
                    cancelAndClearQueue()
                } label: {
                    Text("Cancel & Clear Queue")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.16), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
    }

    // MARK: - Paused by iOS Interruption Recovery View

    private var pausedByIOSView: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.16))
                    .frame(width: 84, height: 84)
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
            }

            VStack(spacing: 8) {
                Text("Paused by iOS")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                Text("iOS reclaimed the hardware video encoder while another app was active. Tap below to resume the remaining \(remainingCount) \(remainingCount == 1 ? "video" : "videos") cleanly.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            VStack(spacing: 12) {
                Button {
                    HapticsManager.shared.buttonTap()
                    autoResumePausedBatch()
                } label: {
                    Label("Resume Remaining (\(remainingCount))", systemImage: "play.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.34, green: 0.86, blue: 1.0), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    cancelAndClearQueue()
                } label: {
                    Text("Cancel & Clear Queue")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.38, blue: 0.42))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)

            Spacer()
        }
        .padding(22)
    }

    // MARK: - Minimal OLED Blackout Overlay

    private var oledBlackoutOverlay: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))

        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                Text("Compressing \(displayIndex) of \(queueTotalCount) • \(ByteSizeFormatter.format(totalSavedBytes)) saved")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .multilineTextAlignment(.center)

                Text("Tap anywhere to wake")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.26))
            }
            .padding(.horizontal, 28)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            isBlackoutActive = false
        }
    }

    // MARK: - Phase 3: Summary Card

    private var queueSummaryView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                    Text("Batch Shrink Complete")
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    Text("\(ByteSizeFormatter.format(totalSavedBytes)) Saved")
                        .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                    HStack(spacing: 14) {
                        Label("\(compressedSuccessCount) compressed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.86))
                        if skippedCount > 0 {
                            Label("\(skippedCount) skipped", systemImage: "minus.circle")
                                .foregroundStyle(.white.opacity(0.56))
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(22)
                .background(Color(red: 0.085, green: 0.105, blue: 0.098), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.35), lineWidth: 1)
                )

                if libraryStore.trashCount > 0 {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash.fill")
                            Text("Review Originals in Trash Queue (\(libraryStore.trashCount))")
                                .font(.headline.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    isQueueFinished = false
                    processedRecords = []
                    selectedIDs.removeAll()
                    startVideoSizeScan()
                } label: {
                    Text("Shrink More Videos")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)

                if !processedRecords.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("QUEUE RESULTS")
                            .font(.caption2.weight(.bold))
                            .tracking(0.7)
                            .foregroundStyle(.white.opacity(0.45))

                        ForEach(processedRecords) { record in
                            processedRecordRow(record)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func processedRecordRow(_ record: PersistedBatchRecord) -> some View {
        HStack(spacing: 10) {
            switch record.outcome {
            case .saved(let orig, let comp, let fps):
                let savedBytes = max(0, orig - comp)
                let savedPct = orig > 0 ? Int((Double(savedBytes) / Double(orig) * 100.0).rounded()) : 0
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(record.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(record.duration)) • \(Int(fps.rounded())) fps")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("\(ByteSizeFormatter.format(orig)) → \(ByteSizeFormatter.format(comp)) (-\(savedPct)%) • Original queued")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                Text("-\(ByteSizeFormatter.format(savedBytes))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

            case .skipped(let reason):
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.white.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(record.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(record.duration))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Skipped • \(reason)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()

            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.24))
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
        }
        .padding(12)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Video Size Scan

    private func startVideoSizeScan() {
        scanTask?.cancel()
        let result = libraryStore.fetchAssets(for: .videos, sortOrder: .newestFirst, timeFilter: .allTime)
        let total = result.count
        scanTotal = total
        scanCompleted = 0
        isScanningVideos = total > 0

        guard total > 0 else {
            items = []
            return
        }

        let box = SendableVideoFetchBox(fetchResult: result)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        scanTask = Task.detached(priority: .userInitiated) {
            var rows: [BatchVideoRowItem] = []
            rows.reserveCapacity(total)
            var newlyComputed: [String: Int64] = [:]

            let batch = 120
            var idx = 0
            while idx < total {
                if Task.isCancelled { return }
                let end = min(idx + batch, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        let id = asset.localIdentifier
                        let bytes: Int64
                        if let cached = cachedSizes[id], cached > 0 {
                            bytes = cached
                        } else {
                            let computed = FileSizeCacheStore.computeAssetByteSize(asset)
                            bytes = computed
                            if computed > 0 {
                                newlyComputed[id] = computed
                            }
                        }
                        rows.append(
                            BatchVideoRowItem(
                                id: id,
                                pixelWidth: asset.pixelWidth,
                                pixelHeight: asset.pixelHeight,
                                duration: asset.duration,
                                fileSizeBytes: bytes,
                                creationDate: asset.creationDate
                            )
                        )
                    }
                }
                idx = end
                let progressDone = idx
                await MainActor.run {
                    scanCompleted = progressDone
                }
            }

            if Task.isCancelled { return }

            rows.sort { lhs, rhs in
                let lk = lhs.fileSizeBytes > 0
                let rk = rhs.fileSizeBytes > 0
                if lk != rk { return lk }
                if lhs.fileSizeBytes == rhs.fileSizeBytes {
                    return (lhs.creationDate ?? .distantPast) > (rhs.creationDate ?? .distantPast)
                }
                return lhs.fileSizeBytes > rhs.fileSizeBytes
            }

            let finalRows = rows
            let discovered = newlyComputed
            await MainActor.run {
                if !discovered.isEmpty {
                    libraryStore.mergeComputedFileSizes(discovered)
                }
                items = finalRows
                isScanningVideos = false
            }
        }
    }

    // MARK: - Queue Execution, Background Keep-Alive & Auto-Resume

    private func startFreshBatchQueue() {
        let targets = selectedItemsOrdered
        guard !targets.isEmpty else { return }

        HapticsManager.shared.buttonTap()
        unfinishedSavedQueue = nil

        let orderedIDs = targets.map(\.id)
        let initialState = PersistedBatchQueueState(
            orderedAssetIDs: orderedIDs,
            pendingAssetIDs: orderedIDs,
            preset: selectedPreset,
            completedRecords: [],
            totalSavedBytes: 0
        )
        resumeQueue(from: initialState)
    }

    private func autoResumePausedBatch() {
        guard isPausedByIOS, let state = activeQueueState, !state.pendingAssetIDs.isEmpty else {
            return
        }
        resumeQueue(from: state)
    }

    private func resumeQueue(from initialState: PersistedBatchQueueState) {
        queueTask?.cancel()
        activeHandle.cancel()

        selectedPreset = initialState.preset
        activeQueueState = initialState
        processedRecords = initialState.completedRecords
        totalSavedBytes = initialState.totalSavedBytes
        queueTotalCount = max(initialState.orderedAssetIDs.count, initialState.completedRecords.count + initialState.pendingAssetIDs.count)

        isPausedByIOS = false
        isQueueFinished = false
        isRunningQueue = true
        currentItemProgress = 0
        currentPhaseLabel = "Preparing…"

        UIApplication.shared.isIdleTimerDisabled = true
        backgroundManager.startBatchSession(
            totalCount: queueTotalCount,
            completedCount: processedRecords.count,
            savedBytes: totalSavedBytes
        )

        let rowLookup = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        queueTask = Task { @MainActor in
            var state = initialState
            await queuePersistence.save(state)

            var pausedDueToInterruption = false
            var cancelledByUser = false

            while let nextID = state.pendingAssetIDs.first {
                if Task.isCancelled {
                    cancelledByUser = true
                    break
                }

                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [nextID], options: nil)
                guard let asset = fetched.firstObject else {
                    // Asset no longer exists in Photos; drop cleanly and continue.
                    state.pendingAssetIDs.removeFirst()
                    activeQueueState = state
                    await queuePersistence.save(state)
                    continue
                }

                let row = rowLookup[nextID]
                    ?? BatchVideoRowItem.fromAsset(asset, cachedBytes: libraryStore.cachedFileSize(for: nextID))

                currentActiveItem = row
                currentItemProgress = 0
                currentPhaseLabel = "Loading video…"

                let handle = CompressionCancellationHandle()
                activeHandle = handle
                let startedInBackground = (UIApplication.shared.applicationState != .active)

                do {
                    let result = try await VideoCompressorService.compressWithSmartCap(
                        phAsset: asset,
                        preset: state.preset,
                        knownOriginalBytes: row.fileSizeBytes,
                        cancellation: handle
                    ) { progress in
                        Task { @MainActor in
                            switch progress {
                            case .downloadingFromCloud(let p):
                                currentPhaseLabel = "Downloading from iCloud…"
                                currentItemProgress = p
                            case .transcoding(let p):
                                currentPhaseLabel = "Shrinking HEVC (Native FPS)…"
                                currentItemProgress = p
                            case .savingToLibrary:
                                currentPhaseLabel = "Saving copy to Photos…"
                                currentItemProgress = 1.0
                            }
                        }
                    }

                    let record: PersistedBatchRecord
                    switch result {
                    case .saved(let orig, let comp, let fps, _, _):
                        let saved = max(0, orig - comp)
                        state.totalSavedBytes += saved
                        totalSavedBytes = state.totalSavedBytes
                        libraryStore.recordVideoCompressionSaved(bytesSaved: saved)
                        libraryStore.queueAssetsForTrash([nextID])
                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: row.resolutionTag,
                            duration: row.duration,
                            outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: fps)
                        )

                    case .skipped(let reason, _, _):
                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: row.resolutionTag,
                            duration: row.duration,
                            outcome: .skipped(reason: reason)
                        )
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
                } catch is CancellationError {
                    cancelledByUser = true
                    break
                } catch {
                    let appNotActive = startedInBackground || (UIApplication.shared.applicationState != .active)
                    if BatchQueuePersistenceStore.isRecoverableBackgroundInterruption(
                        error,
                        appWasBackgrounded: appNotActive
                    ) {
                        // Keep `nextID` at the front of `pendingAssetIDs`, save queue, pause & notify user.
                        pausedDueToInterruption = true
                        activeQueueState = state
                        await queuePersistence.save(state)
                        backgroundManager.notifyBatchPausedByIOS(remainingCount: state.pendingAssetIDs.count)
                        break
                    }

                    // Non-interruption error in foreground: record and advance cleanly.
                    let failRecord = PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: row.resolutionTag,
                        duration: row.duration,
                        outcome: .failed(message: error.localizedDescription)
                    )
                    state.pendingAssetIDs.removeFirst()
                    state.completedRecords.append(failRecord)
                    processedRecords = state.completedRecords
                    activeQueueState = state
                    await queuePersistence.save(state)
                    backgroundManager.updateProgress(
                        completedCount: state.completedRecords.count,
                        totalCount: queueTotalCount,
                        savedBytes: state.totalSavedBytes
                    )
                }
            }

            // Teardown active session cleanly across every exit path.
            UIApplication.shared.isIdleTimerDisabled = false
            isBlackoutActive = false
            currentActiveItem = nil
            isRunningQueue = false

            if pausedDueToInterruption {
                isPausedByIOS = true
                backgroundManager.stopBatchSession(succeeded: false)
            } else if cancelledByUser {
                backgroundManager.stopBatchSession(succeeded: false)
            } else {
                // Finished cleanly: clear persisted queue file & send background completion notification if needed.
                await queuePersistence.clear()
                activeQueueState = nil
                unfinishedSavedQueue = nil
                isQueueFinished = true
                backgroundManager.stopBatchSession(succeeded: true)

                let shrunk = state.completedRecords.filter {
                    if case .saved = $0.outcome { return true }
                    return false
                }.count
                backgroundManager.notifyBatchCompletedIfBackgrounded(
                    shrunkCount: shrunk,
                    savedBytes: state.totalSavedBytes
                )
                if shrunk > 0 {
                    HapticsManager.shared.deletionSucceeded()
                }
            }
        }
    }

    private func stopActiveQueueKeepingPersistence() {
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunningQueue = false
        backgroundManager.stopBatchSession(succeeded: false)
    }

    private func cancelAndClearQueue() {
        HapticsManager.shared.buttonTap()
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunningQueue = false
        isPausedByIOS = false
        activeQueueState = nil
        unfinishedSavedQueue = nil
        backgroundManager.stopBatchSession(succeeded: false)

        Task {
            await queuePersistence.clear()
        }

        if !processedRecords.isEmpty {
            isQueueFinished = true
        }
    }
}

// MARK: - Selectable Video Row

private struct BatchVideoSelectRow: View {
    let item: BatchVideoRowItem
    let isSelected: Bool
    let libraryStore: PhotoLibraryStore
    let onToggle: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var fps: Double?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white.opacity(0.3))

                ZStack {
                    Color(red: 0.12, green: 0.12, blue: 0.14)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 58, height: 58)
                            .clipped()
                    } else {
                        Image(systemName: "video.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(resolutionFPSLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(item.is4K ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                item.is4K
                                    ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.18)
                                    : Color.white.opacity(0.10),
                                in: Capsule()
                            )

                        Text(AssetMetadataOverlay.formattedDuration(item.duration))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.7))
                    }

                    if let date = item.creationDate {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }

                Spacer(minLength: 6)

                Text(item.fileSizeBytes > 0 ? ByteSizeFormatter.format(item.fileSizeBytes) : "iCloud")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(item.fileSizeBytes > 0 ? .white : Color(red: 0.62, green: 0.80, blue: 1.0))
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isSelected
                            ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.10)
                            : Color(red: 0.085, green: 0.085, blue: 0.098)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.55) : Color.white.opacity(0.07),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .task(id: item.id) {
            loadThumbAndFPS()
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                MediaCacheManager.shared.cancelRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
        }
    }

    private var resolutionFPSLabel: String {
        if let fps, fps > 0 {
            return "\(item.resolutionTag) • \(Int(fps.rounded()))fps"
        }
        return item.resolutionTag
    }

    private func loadThumbAndFPS() {
        guard thumbnail == nil else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = fetched.firstObject else { return }

        let px = MediaCacheManager.pixelSize(for: CGSize(width: 58, height: 58), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { img in
            if let img { thumbnail = img }
        }

        if let cached = libraryStore.cachedVideoFPS(for: item.id) {
            fps = cached
        } else {
            Task {
                fps = await libraryStore.resolveVideoFPS(for: asset)
            }
        }
    }
}
