import AVFoundation
import CoreMedia
import Photos
import SwiftUI

/// Lightweight `AVPlayerLayer` host used inside the Shrink sheet to preview the exact trimmed range.
private struct TrimPreviewPlayerView: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        view.playerLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        if uiView.playerLayer?.player !== player {
            uiView.playerLayer?.player = player
        }
    }

    final class HostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
}

/// Interactive single-video Trim + 60fps-preserving HEVC Shrink sheet.
/// Trims, resizes, and HEVC-encodes in a single hardware `AVAssetReader` + `AVAssetWriter` pass.
struct VideoCompressSheet: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let targetAlbumID: String?
    let onOriginalQueued: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var specs: VideoSourceSpecs?
    @State private var selectedPreset: VideoCompressionPreset = .fullHD1080p
    @State private var phase: SheetPhase = .loadingSpecs
    @State private var queuedOriginal = false
    @State private var cancellationHandle = CompressionCancellationHandle()
    @State private var activeTask: Task<Void, Never>?

    // Trim state & filmstrip preview
    @State private var filmstrip: [UIImage] = []
    @State private var isLoadingFilmstrip = true
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 1
    @State private var totalDuration: Double = 1
    @State private var previewPlayer: AVPlayer?
    @State private var isPlayingPreview = false
    @State private var playheadSeconds: Double = 0
    @State private var previewTimeObserver: Any?

    private enum SheetPhase {
        case loadingSpecs
        case ready
        case downloading(Double)
        case transcoding(Double)
        case saving
        case completed(
            originalBytes: Int64,
            compressedBytes: Int64,
            preservedFPS: Double,
            originalDuration: TimeInterval,
            outputDuration: TimeInterval
        )
        case skipped(reason: String, originalBytes: Int64, attemptedBytes: Int64?)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .downloading, .transcoding, .saving:
                return true
            default:
                return false
            }
        }
    }

    init(
        asset: PHAsset,
        libraryStore: PhotoLibraryStore,
        targetAlbumID: String? = nil,
        onOriginalQueued: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.targetAlbumID = targetAlbumID
        self.onOriginalQueued = onOriginalQueued
        let initialDuration = max(asset.duration, 0.5)
        _totalDuration = State(initialValue: initialDuration)
        _trimEnd = State(initialValue: initialDuration)
    }

    private var isTrimmed: Bool {
        trimStart > 0.05 || trimEnd < (totalDuration - 0.05)
    }

    private var trimmedDuration: Double {
        max(0.5, trimEnd - trimStart)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        sourceSpecsCard

                        switch phase {
                        case .loadingSpecs:
                            HStack(spacing: 12) {
                                ProgressView().tint(.white)
                                Text("Inspecting video stream…")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)

                        case .ready:
                            trimRangeSection
                            presetSelectionSection
                            startCompressButton

                        case .downloading(let progress):
                            progressSection(
                                title: "Downloading from iCloud…",
                                subtitle: "Fetching full video before hardware HEVC transcoding",
                                progress: progress
                            )

                        case .transcoding(let progress):
                            progressSection(
                                title: isTrimmed ? "Trimming & Shrinking (HEVC)…" : "Shrinking Video (HEVC)…",
                                subtitle: "Single-pass hardware encode • Preserving exact \(specs?.formattedFPS ?? "original") FPS",
                                progress: progress
                            )

                        case .saving:
                            progressSection(
                                title: "Saving to Photo Library…",
                                subtitle: "Preserving original capture date & location",
                                progress: 1.0
                            )

                        case .completed(let origBytes, let compBytes, let fps, let origDur, let outDur):
                            completedSection(
                                originalBytes: origBytes,
                                compressedBytes: compBytes,
                                preservedFPS: fps,
                                originalDuration: origDur,
                                outputDuration: outDur
                            )

                        case .skipped(let reason, let originalBytes, let attemptedBytes):
                            skippedSection(
                                reason: reason,
                                originalBytes: originalBytes,
                                attemptedBytes: attemptedBytes
                            )

                        case .failed(let message):
                            failedSection(message: message)
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Trim & Shrink Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(phase.isRunning ? "Cancel" : "Done") {
                        if phase.isRunning {
                            cancelCompression()
                        } else {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(phase.isRunning)
        .task {
            await loadSpecsAndFilmstrip()
        }
        .onDisappear {
            teardownPreviewPlayer()
            cancellationHandle.cancel()
            activeTask?.cancel()
        }
    }

    // MARK: - Source Specs Header

    private var sourceSpecsCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.24),
                                Color(red: 0.44, green: 0.42, blue: 1.0).opacity(0.24)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 48, height: 48)
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Source Video")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))

                if let specs {
                    Text(specs.summaryLine)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("Duration \(Self.formatPreciseTime(specs.duration)) • Native FPS locked")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                } else {
                    Text("\(asset.pixelWidth)×\(asset.pixelHeight) • \(AssetMetadataOverlay.formattedDuration(asset.duration))")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

            Spacer()
        }
        .padding(14)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Trim Range Bar + Filmstrip + Playhead Preview

    private var trimRangeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Trim Clip (Optional)", systemImage: "scissors")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))

                Spacer()

                if isTrimmed {
                    Button("Reset Trim") {
                        HapticsManager.shared.buttonTap()
                        trimStart = 0
                        trimEnd = totalDuration
                        seekPreview(to: 0)
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                    .buttonStyle(.plain)
                }
            }

            // Compact trimmed preview video viewport + play/pause toggle
            if let player = previewPlayer {
                ZStack(alignment: .bottomTrailing) {
                    TrimPreviewPlayerView(player: player)
                        .frame(height: 164)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            togglePreviewPlayback()
                        }

                    Button {
                        togglePreviewPlayback()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isPlayingPreview ? "pause.fill" : "play.fill")
                                .font(.caption2.weight(.bold))
                            Text(isPlayingPreview ? "Pause" : "Preview Cut")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                }
            }

            // Filmstrip timeline with draggable Start & End handles
            TrimFilmstripSlider(
                thumbnails: filmstrip,
                isLoading: isLoadingFilmstrip,
                totalDuration: totalDuration,
                trimStart: $trimStart,
                trimEnd: $trimEnd,
                playheadSeconds: playheadSeconds,
                onScrubTime: { seconds in
                    pausePreview()
                    seekPreview(to: seconds)
                }
            )
            .frame(height: 54)

            // Timestamp readout row: Start, End, New Duration
            HStack {
                timestampChip(label: "START", value: Self.formatPreciseTime(trimStart))
                Spacer()
                timestampChip(label: "NEW DURATION", value: Self.formatPreciseTime(trimmedDuration), accent: true)
                Spacer()
                timestampChip(label: "END", value: Self.formatPreciseTime(trimEnd))
            }
        }
        .padding(14)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func timestampChip(label: String, value: String, accent: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(accent ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white)
        }
    }

    // MARK: - Resolution Presets

    private var presetSelectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Output Resolution (Original FPS Preserved)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))

            if let specs {
                ForEach(VideoCompressionPreset.allCases) { preset in
                    let enabled = preset.isEnabled(for: specs, isTrimmed: isTrimmed)
                    let isSelected = selectedPreset == preset

                    Button {
                        guard enabled else { return }
                        HapticsManager.shared.buttonTap()
                        selectedPreset = preset
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(
                                    !enabled
                                        ? .white.opacity(0.18)
                                        : (isSelected ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white.opacity(0.35))
                                )

                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(preset.title) • Keep Original FPS")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(enabled ? .white : .white.opacity(0.35))

                                Text(
                                    enabled
                                        ? "\(preset.bitrateLabel(for: specs)) • Keeps \(specs.formattedFPS)"
                                        : "Source is already at or below \(preset.title)"
                                )
                                .font(.caption)
                                .foregroundStyle(enabled ? .white.opacity(0.6) : .white.opacity(0.3))
                            }

                            Spacer()
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(
                                    isSelected && enabled
                                        ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.14)
                                        : Color(red: 0.09, green: 0.09, blue: 0.11)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    isSelected && enabled
                                        ? Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.65)
                                        : Color.white.opacity(0.08),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                }
            }
        }
    }

    private var startCompressButton: some View {
        Button {
            startCompression()
        } label: {
            Label(
                isTrimmed ? "Trim, Shrink & Save Copy" : "Shrink & Save Copy",
                systemImage: "sparkles"
            )
            .font(.headline.weight(.bold))
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    // MARK: - Progress, Completed, & Error Views

    private func progressSection(title: String, subtitle: String, progress: Double) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                HStack {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(min(max(progress, 0), 1) * 100))%")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                }

                ProgressView(value: min(max(progress, 0), 1))
                    .tint(Color(red: 0.34, green: 0.86, blue: 1.0))

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            Button(role: .destructive) {
                cancelCompression()
            } label: {
                Text("Cancel Compression")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func completedSection(
        originalBytes: Int64,
        compressedBytes: Int64,
        preservedFPS: Double,
        originalDuration: TimeInterval,
        outputDuration: TimeInterval
    ) -> some View {
        let saved = max(0, originalBytes - compressedBytes)
        let pct = originalBytes > 0 ? Int((Double(saved) / Double(originalBytes) * 100.0).rounded()) : 0
        let alreadyInTrash = libraryStore.trashQueueSet.contains(asset.localIdentifier) || queuedOriginal
        let durationChanged = abs(originalDuration - outputDuration) > 0.2

        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                Text(durationChanged ? "Trimmed & Shrunk Copy Saved!" : "Compressed Copy Saved!")
                    .font(.title3.bold())
                    .foregroundStyle(.white)

                Text("\(ByteSizeFormatter.format(originalBytes)) → \(ByteSizeFormatter.format(compressedBytes))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)

                if durationChanged {
                    Text("Duration \(Self.formatPreciseTime(originalDuration)) → \(Self.formatPreciseTime(outputDuration))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                }

                HStack(spacing: 8) {
                    Text("Saved \(ByteSizeFormatter.format(saved)) (\(pct)%)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                    Text("•")
                        .foregroundStyle(.white.opacity(0.35))
                    Text("\(Int(preservedFPS.rounded())) fps kept")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(18)
            .background(Color(red: 0.09, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.35), lineWidth: 1)
            )

            if alreadyInTrash {
                HStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                    Text("Original video is queued in Trash Queue for batch deletion.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.12, green: 0.09, blue: 0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Button {
                    HapticsManager.shared.buttonTap()
                    libraryStore.queueAssetsForTrash([asset.localIdentifier])
                    queuedOriginal = true
                    onOriginalQueued?()
                } label: {
                    Label("Queue Original for Trash", systemImage: "trash.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func skippedSection(reason: String, originalBytes: Int64, attemptedBytes: Int64?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))

            Text(reason)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            if let attemptedBytes, attemptedBytes > 0 {
                Text("The \(selectedPreset.title) output (\(ByteSizeFormatter.format(attemptedBytes))) did not save at least 5% over the original (\(ByteSizeFormatter.format(originalBytes))), so nothing was saved.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
            } else {
                Text("This video is already efficiently encoded at a lean HEVC bitrate without needing recompression.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
            }

            Button {
                phase = .ready
            } label: {
                Text("Try Lower Resolution or Trim")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func failedSection(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.24))

            Text("Compression Failed")
                .font(.headline)
                .foregroundStyle(.white)

            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)

            Button {
                phase = .ready
            } label: {
                Text("Try Again")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Loading & Preview Playback

    private func loadSpecsAndFilmstrip() async {
        let knownBytes = libraryStore.cachedFileSize(for: asset.localIdentifier)
        if let loaded = try? await VideoCompressorService.inspectSpecs(
            for: asset,
            knownByteSize: knownBytes,
            cancellation: cancellationHandle
        ) {
            specs = loaded
            let dur = max(loaded.duration, 0.5)
            totalDuration = dur
            trimStart = 0
            trimEnd = dur
            playheadSeconds = 0

            if VideoCompressionPreset.fullHD1080p.isEnabled(for: loaded) {
                selectedPreset = .fullHD1080p
            } else if VideoCompressionPreset.qhd1440p.isEnabled(for: loaded) {
                selectedPreset = .qhd1440p
            } else {
                selectedPreset = .hd720p
            }
        }
        phase = .ready

        let preview = await VideoCompressorService.loadTrimPreviewAndFilmstrip(
            for: asset,
            frameCount: 9,
            cancellation: cancellationHandle
        )
        guard !Task.isCancelled else { return }
        filmstrip = preview.thumbnails
        isLoadingFilmstrip = false

        if let item = preview.playerItem {
            setupPreviewPlayer(with: item)
        }
    }

    private func setupPreviewPlayer(with item: AVPlayerItem) {
        teardownPreviewPlayer()
        let player = AVPlayer(playerItem: item)
        player.isMuted = libraryStore.isVideoMuted
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        previewTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            Task { @MainActor in
                let sec = time.seconds
                guard sec.isFinite else { return }
                playheadSeconds = sec
                if isPlayingPreview && sec >= trimEnd {
                    seekPreview(to: trimStart)
                    previewPlayer?.play()
                }
            }
        }
        previewPlayer = player
    }

    private func togglePreviewPlayback() {
        guard let player = previewPlayer else { return }
        HapticsManager.shared.buttonTap()
        if isPlayingPreview {
            pausePreview()
        } else {
            if !libraryStore.isVideoMuted {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            player.isMuted = libraryStore.isVideoMuted
            if playheadSeconds < trimStart || playheadSeconds >= (trimEnd - 0.1) {
                seekPreview(to: trimStart)
            }
            isPlayingPreview = true
            player.play()
        }
    }

    private func pausePreview() {
        isPlayingPreview = false
        previewPlayer?.pause()
    }

    private func seekPreview(to seconds: Double) {
        let clamped = min(max(seconds, 0), totalDuration)
        playheadSeconds = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        previewPlayer?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func teardownPreviewPlayer() {
        isPlayingPreview = false
        if let player = previewPlayer {
            player.pause()
            if let observer = previewTimeObserver {
                player.removeTimeObserver(observer)
                previewTimeObserver = nil
            }
            player.replaceCurrentItem(with: nil)
        }
        previewPlayer = nil
    }

    // MARK: - Transcode Actions

    private func startCompression() {
        HapticsManager.shared.buttonTap()
        pausePreview()
        cancellationHandle = CompressionCancellationHandle()
        phase = .transcoding(0)

        let preset = selectedPreset
        let knownBytes = specs?.fileSizeBytes ?? libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let handle = cancellationHandle
        let activeTrimRange: CMTimeRange? = isTrimmed
            ? CMTimeRange(
                start: CMTime(seconds: trimStart, preferredTimescale: 600),
                duration: CMTime(seconds: trimmedDuration, preferredTimescale: 600)
            )
            : nil

        activeTask = Task {
            do {
                let result = try await VideoCompressorService.compressAndSave(
                    phAsset: asset,
                    preset: preset,
                    trimRange: activeTrimRange,
                    targetAlbumID: targetAlbumID,
                    knownOriginalBytes: knownBytes,
                    cancellation: handle
                ) { progress in
                    Task { @MainActor in
                        switch progress {
                        case .downloadingFromCloud(let value):
                            phase = .downloading(value)
                        case .transcoding(let value):
                            phase = .transcoding(value)
                        case .savingToLibrary:
                            phase = .saving
                        }
                    }
                }

                switch result {
                case .saved(let origBytes, let compBytes, let fps, let origDur, let outDur):
                    let saved = max(0, origBytes - compBytes)
                    libraryStore.recordCompressionSaved(
                        originalAssetID: asset.localIdentifier,
                        bytesSaved: saved
                    )
                    HapticsManager.shared.deletionSucceeded()
                    phase = .completed(
                        originalBytes: origBytes,
                        compressedBytes: compBytes,
                        preservedFPS: fps,
                        originalDuration: origDur,
                        outputDuration: outDur
                    )

                case .skipped(let reason, let originalBytes, let attemptedBytes):
                    phase = .skipped(
                        reason: reason,
                        originalBytes: originalBytes,
                        attemptedBytes: attemptedBytes
                    )
                }
            } catch is CancellationError {
                phase = .ready
            } catch {
                HapticsManager.shared.deletionFailed()
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func cancelCompression() {
        HapticsManager.shared.buttonTap()
        cancellationHandle.cancel()
        activeTask?.cancel()
        activeTask = nil
        phase = .ready
    }

    private static func formatPreciseTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00.0" }
        let mins = Int(seconds) / 60
        let rem = seconds - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, rem)
    }
}

// MARK: - Interactive Draggable Filmstrip Trim Bar

private struct TrimFilmstripSlider: View {
    let thumbnails: [UIImage]
    let isLoading: Bool
    let totalDuration: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let playheadSeconds: Double
    let onScrubTime: (Double) -> Void

    private let handleWidth: CGFloat = 18
    private let minClipSeconds: Double = 0.5

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, handleWidth * 2 + 10)
            let usableWidth = max(1, totalWidth - handleWidth * 2)
            let safeTotal = max(totalDuration, 0.5)

            let startFraction = min(max(trimStart / safeTotal, 0), 1)
            let endFraction = min(max(trimEnd / safeTotal, 0), 1)
            let playheadFraction = min(max(playheadSeconds / safeTotal, 0), 1)

            let startX = startFraction * usableWidth
            let endX = endFraction * usableWidth
            let activeWidth = max(handleWidth * 2, (endX - startX) + handleWidth * 2)

            ZStack(alignment: .leading) {
                // Filmstrip background
                HStack(spacing: 0) {
                    if thumbnails.isEmpty {
                        Rectangle()
                            .fill(Color(red: 0.14, green: 0.14, blue: 0.17))
                            .overlay {
                                if isLoading {
                                    ProgressView().controlSize(.mini).tint(.white.opacity(0.5))
                                }
                            }
                    } else {
                        ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, thumb in
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .clipped()
                        }
                    }
                }
                .frame(width: totalWidth, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Left dimmed mask
                if startX > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.68))
                        .frame(width: startX + handleWidth * 0.5, height: geo.size.height)
                        .allowsHitTesting(false)
                }

                // Right dimmed mask
                let rightMaskWidth = max(0, usableWidth - endX)
                if rightMaskWidth > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.68))
                        .frame(width: rightMaskWidth + handleWidth * 0.5, height: geo.size.height)
                        .offset(x: endX + handleWidth * 1.5)
                        .allowsHitTesting(false)
                }

                // Playhead indicator line
                Capsule()
                    .fill(Color.white)
                    .frame(width: 2.5, height: geo.size.height - 6)
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .offset(x: handleWidth + playheadFraction * usableWidth - 1.25)
                    .allowsHitTesting(false)

                // Active trim border box (top & bottom rails)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0), lineWidth: 2.5)
                    .frame(width: activeWidth, height: geo.size.height)
                    .offset(x: startX)
                    .allowsHitTesting(false)

                // Left (Start) drag handle
                trimHandle(isLeft: true)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: startX)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimSliderTrack"))
                            .onChanged { value in
                                let proposedX = min(max(0, value.location.x - handleWidth / 2), endX)
                                let proposedSec = (proposedX / usableWidth) * safeTotal
                                let maxStart = max(0, trimEnd - minClipSeconds)
                                let clamped = min(max(0, proposedSec), maxStart)
                                trimStart = clamped
                                onScrubTime(clamped)
                            }
                    )

                // Right (End) drag handle
                trimHandle(isLeft: false)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: endX + handleWidth)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimSliderTrack"))
                            .onChanged { value in
                                let proposedX = min(max(startX, value.location.x - handleWidth * 1.5), usableWidth)
                                let proposedSec = (proposedX / usableWidth) * safeTotal
                                let minEnd = min(safeTotal, trimStart + minClipSeconds)
                                let clamped = min(max(minEnd, proposedSec), safeTotal)
                                trimEnd = clamped
                                onScrubTime(clamped)
                            }
                    )
            }
            .coordinateSpace(name: "trimSliderTrack")
        }
    }

    private func trimHandle(isLeft: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isLeft ? 10 : 2,
            bottomLeadingRadius: isLeft ? 10 : 2,
            bottomTrailingRadius: isLeft ? 2 : 10,
            topTrailingRadius: isLeft ? 2 : 10
        )
        .fill(Color(red: 0.34, green: 0.86, blue: 1.0))
        .overlay {
            Capsule()
                .fill(Color.black.opacity(0.65))
                .frame(width: 3, height: 18)
        }
        .contentShape(Rectangle().inset(by: -10))
    }
}
