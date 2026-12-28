import Photos
import SwiftUI

/// Compact bottom sheet allowing the user to shrink a video with hardware HEVC
/// while strictly preserving its exact source frame rate (60fps stays 60fps).
struct VideoCompressSheet: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let onOriginalQueued: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var specs: VideoSourceSpecs?
    @State private var selectedPreset: VideoCompressionPreset = .fullHD1080p
    @State private var phase: SheetPhase = .loadingSpecs
    @State private var queuedOriginal = false
    @State private var cancellationHandle = CompressionCancellationHandle()
    @State private var activeTask: Task<Void, Never>?

    private enum SheetPhase {
        case loadingSpecs
        case ready
        case downloading(Double)
        case transcoding(Double)
        case saving
        case completed(originalBytes: Int64, compressedBytes: Int64, preservedFPS: Double)
        case alreadyOptimized(originalBytes: Int64, attemptedBytes: Int64)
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
        onOriginalQueued: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.onOriginalQueued = onOriginalQueued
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
                                title: "Shrinking Video (HEVC)…",
                                subtitle: "Preserving exact \(specs?.formattedFPS ?? "original") frame rate & orientation",
                                progress: progress
                            )

                        case .saving:
                            progressSection(
                                title: "Saving to Photo Library…",
                                subtitle: "Preserving original capture date & location",
                                progress: 1.0
                            )

                        case .completed(let originalBytes, let compressedBytes, let preservedFPS):
                            completedSection(
                                originalBytes: originalBytes,
                                compressedBytes: compressedBytes,
                                preservedFPS: preservedFPS
                            )

                        case .alreadyOptimized(let originalBytes, let attemptedBytes):
                            alreadyOptimizedSection(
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
            .navigationTitle("Shrink Video")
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
            await loadSpecs()
        }
        .onDisappear {
            cancellationHandle.cancel()
            activeTask?.cancel()
        }
    }

    // MARK: - Subviews

    private var sourceSpecsCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(red: 0.72, green: 0.44, blue: 1.0).opacity(0.18))
                    .frame(width: 48, height: 48)
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color(red: 0.76, green: 0.50, blue: 1.0))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Source Video")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))

                if let specs {
                    Text(specs.summaryLine)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("Duration \(AssetMetadataOverlay.formattedDuration(specs.duration)) • Original FPS locked")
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

    private var presetSelectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose Output Resolution")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))

            if let specs {
                ForEach(VideoCompressionPreset.allCases) { preset in
                    let enabled = preset.isEnabled(for: specs)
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
                                        : (isSelected ? Color(red: 0.35, green: 0.62, blue: 1.0) : .white.opacity(0.35))
                                )

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("\(preset.title) • Keep Original FPS")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(enabled ? .white : .white.opacity(0.35))
                                }
                                Text(
                                    enabled
                                        ? "\(preset.bitrateLabel(forFPS: specs.nominalFPS)) • Keeps \(specs.formattedFPS)"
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
                                        ? Color(red: 0.35, green: 0.56, blue: 1.0).opacity(0.14)
                                        : Color(red: 0.09, green: 0.09, blue: 0.11)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    isSelected && enabled
                                        ? Color(red: 0.35, green: 0.62, blue: 1.0).opacity(0.65)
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
            Label("Shrink & Save Copy", systemImage: "sparkles")
                .font(.headline.weight(.bold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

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
                        .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))
                }

                ProgressView(value: min(max(progress, 0), 1))
                    .tint(Color(red: 0.35, green: 0.62, blue: 1.0))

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
        preservedFPS: Double
    ) -> some View {
        let saved = max(0, originalBytes - compressedBytes)
        let pct = originalBytes > 0 ? Int((Double(saved) / Double(originalBytes) * 100.0).rounded()) : 0
        let alreadyInTrash = libraryStore.trashQueueSet.contains(asset.localIdentifier) || queuedOriginal

        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                Text("Compressed Copy Saved!")
                    .font(.title3.bold())
                    .foregroundStyle(.white)

                Text("\(ByteSizeFormatter.format(originalBytes)) → \(ByteSizeFormatter.format(compressedBytes))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)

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

    private func alreadyOptimizedSection(originalBytes: Int64, attemptedBytes: Int64) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))

            Text("Already Well Compressed")
                .font(.headline)
                .foregroundStyle(.white)

            Text("The \(selectedPreset.title) output (\(ByteSizeFormatter.format(attemptedBytes))) was not smaller than the original (\(ByteSizeFormatter.format(originalBytes))), so nothing was saved.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)

            Button {
                phase = .ready
            } label: {
                Text("Try Lower Resolution")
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

    // MARK: - Actions

    private func loadSpecs() async {
        let knownBytes = libraryStore.cachedFileSize(for: asset.localIdentifier)
        let loaded = try? await VideoCompressorService.inspectSpecs(
            for: asset,
            knownByteSize: knownBytes,
            cancellation: cancellationHandle
        )
        if let loaded {
            specs = loaded
            // Pick the highest enabled preset by default (e.g. 1080p for 4K, 720p for low-bitrate 1080p).
            if VideoCompressionPreset.fullHD1080p.isEnabled(for: loaded) {
                selectedPreset = .fullHD1080p
            } else if VideoCompressionPreset.qhd1440p.isEnabled(for: loaded) {
                selectedPreset = .qhd1440p
            } else {
                selectedPreset = .hd720p
            }
        }
        phase = .ready
    }

    private func startCompression() {
        HapticsManager.shared.buttonTap()
        cancellationHandle = CompressionCancellationHandle()
        phase = .transcoding(0)

        let preset = selectedPreset
        let knownBytes = specs?.fileSizeBytes ?? libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let handle = cancellationHandle

        activeTask = Task {
            do {
                let result = try await VideoCompressorService.compressAndSave(
                    phAsset: asset,
                    preset: preset,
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
                case .saved(let originalBytes, let compressedBytes, let preservedFPS):
                    let saved = max(0, originalBytes - compressedBytes)
                    libraryStore.recordVideoCompressionSaved(bytesSaved: saved)
                    HapticsManager.shared.deletionSucceeded()
                    phase = .completed(
                        originalBytes: originalBytes,
                        compressedBytes: compressedBytes,
                        preservedFPS: preservedFPS
                    )

                case .alreadyOptimized(let originalBytes, let attemptedBytes):
                    phase = .alreadyOptimized(originalBytes: originalBytes, attemptedBytes: attemptedBytes)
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
}
