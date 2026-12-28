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
}

private enum BatchItemOutcome: Sendable {
    case saved(originalBytes: Int64, compressedBytes: Int64, fps: Double)
    case skipped(reason: String)
    case failed(String)
}

private struct BatchProcessedRecord: Identifiable, Sendable {
    let id: String
    let resolutionTag: String
    let duration: TimeInterval
    let outcome: BatchItemOutcome
}

/// Dedicated Batch 60fps Video Shrink tool using Smart Cap presets (never upscales, preserves native FPS,
/// skips already-optimal clips < 5% smaller, keeps screen awake while running, and queues originals to Trash).
struct BatchVideoShrinkView: View {
    let libraryStore: PhotoLibraryStore

    @State private var items: [BatchVideoRowItem] = []
    @State private var selectedIDs: Set<String> = []
    @State private var selectedPreset: SmartCapPreset = .cap1080p

    // Progressive scan state
    @State private var isScanningVideos = true
    @State private var scanCompleted = 0
    @State private var scanTotal = 0
    @State private var scanTask: Task<Void, Never>?

    // Sequential queue execution state
    @State private var isRunningQueue = false
    @State private var isQueueFinished = false
    @State private var currentQueueIndex = 0
    @State private var queueTotalCount = 0
    @State private var currentItemProgress: Double = 0
    @State private var currentPhaseLabel: String = ""
    @State private var currentActiveItem: BatchVideoRowItem?
    @State private var totalSavedBytes: Int64 = 0
    @State private var processedRecords: [BatchProcessedRecord] = []
    @State private var queueTask: Task<Void, Never>?
    @State private var activeHandle = CompressionCancellationHandle()

    @State private var showTrashSheet = false

    private var selectedItemsOrdered: [BatchVideoRowItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedItemsOrdered.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isRunningQueue {
                queueRunnerView
            } else if isQueueFinished {
                queueSummaryView
            } else {
                selectionListView
            }
        }
        .navigationTitle("Batch 60fps Shrink")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .task {
            if items.isEmpty {
                startVideoSizeScan()
            }
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
            cancelQueueAndRestoreIdleTimer()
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

            if items.isEmpty && !isScanningVideos {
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
                        smartCapSelectorCard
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
                startBatchQueue()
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
        VStack(spacing: 20) {
            Spacer(minLength: 12)

            VStack(spacing: 14) {
                HStack {
                    Text("Processing \(min(currentQueueIndex + 1, max(queueTotalCount, 1))) of \(queueTotalCount)")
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
                        ? (Double(currentQueueIndex) + currentItemProgress) / Double(queueTotalCount)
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
                Text("Screen stays awake while shrinking 1 video at a time.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))

                Button(role: .destructive) {
                    cancelQueueAndRestoreIdleTimer()
                } label: {
                    Text("Cancel Remaining Queue")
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

    private func processedRecordRow(_ record: BatchProcessedRecord) -> some View {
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

    // MARK: - Actions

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

            // Sort Largest First, placing 0-byte uncached iCloud stubs at the end.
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

    private func startBatchQueue() {
        let targets = selectedItemsOrdered
        guard !targets.isEmpty else { return }

        HapticsManager.shared.buttonTap()
        isRunningQueue = true
        isQueueFinished = false
        currentQueueIndex = 0
        queueTotalCount = targets.count
        currentItemProgress = 0
        currentPhaseLabel = "Preparing…"
        totalSavedBytes = 0
        processedRecords = []

        // Keep device awake while processing queue sequentially.
        UIApplication.shared.isIdleTimerDisabled = true

        let preset = selectedPreset
        queueTask = Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                isRunningQueue = false
            }

            for (idx, row) in targets.enumerated() {
                if Task.isCancelled { break }
                currentQueueIndex = idx
                currentActiveItem = row
                currentItemProgress = 0
                currentPhaseLabel = "Loading video…"

                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [row.id], options: nil)
                guard let asset = fetched.firstObject else { continue }

                let handle = CompressionCancellationHandle()
                activeHandle = handle

                do {
                    let result = try await VideoCompressorService.compressWithSmartCap(
                        phAsset: asset,
                        preset: preset,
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

                    switch result {
                    case .saved(let orig, let comp, let fps, _, _):
                        let saved = max(0, orig - comp)
                        totalSavedBytes += saved
                        libraryStore.recordVideoCompressionSaved(bytesSaved: saved)
                        // Automatically queue the bloated original into Trash Queue (never silent-delete).
                        libraryStore.queueAssetsForTrash([row.id])
                        processedRecords.append(
                            BatchProcessedRecord(
                                id: row.id,
                                resolutionTag: row.resolutionTag,
                                duration: row.duration,
                                outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: fps)
                            )
                        )

                    case .skipped(let reason, _, _):
                        processedRecords.append(
                            BatchProcessedRecord(
                                id: row.id,
                                resolutionTag: row.resolutionTag,
                                duration: row.duration,
                                outcome: .skipped(reason: reason)
                            )
                        )
                    }
                } catch is CancellationError {
                    break
                } catch {
                    processedRecords.append(
                        BatchProcessedRecord(
                            id: row.id,
                            resolutionTag: row.resolutionTag,
                            duration: row.duration,
                            outcome: .failed(error.localizedDescription)
                        )
                    )
                }
            }

            currentActiveItem = nil
            isQueueFinished = true
            if compressedSuccessCount > 0 {
                HapticsManager.shared.deletionSucceeded()
            }
        }
    }

    private func cancelQueueAndRestoreIdleTimer() {
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if isRunningQueue {
            isRunningQueue = false
            isQueueFinished = !processedRecords.isEmpty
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
